import { execFileSync } from "node:child_process";
import * as crypto from "node:crypto";
import * as fs from "node:fs";
import * as path from "node:path";
import * as cdk from "aws-cdk-lib";
import { Construct } from "constructs";
import * as cognito from "aws-cdk-lib/aws-cognito";
import * as dynamodb from "aws-cdk-lib/aws-dynamodb";
import * as lambda from "aws-cdk-lib/aws-lambda";
import { NodejsFunction } from "aws-cdk-lib/aws-lambda-nodejs";
import { DynamoEventSource, SqsDlq } from "aws-cdk-lib/aws-lambda-event-sources";
import * as s3 from "aws-cdk-lib/aws-s3";
import * as sqs from "aws-cdk-lib/aws-sqs";
import * as iam from "aws-cdk-lib/aws-iam";
import * as events from "aws-cdk-lib/aws-events";
import * as targets from "aws-cdk-lib/aws-events-targets";
import * as apigw from "aws-cdk-lib/aws-apigatewayv2";
import { HttpLambdaIntegration } from "aws-cdk-lib/aws-apigatewayv2-integrations";
import { HttpUserPoolAuthorizer } from "aws-cdk-lib/aws-apigatewayv2-authorizers";
import * as cw from "aws-cdk-lib/aws-cloudwatch";
import * as logs from "aws-cdk-lib/aws-logs";
import { StreaklyObservability } from "./observability";

export interface StreaklyStackProps extends cdk.StackProps {
  stage: string;
}

export class StreaklyStack extends cdk.Stack {
  constructor(scope: Construct, id: string, props: StreaklyStackProps) {
    super(scope, id, props);
    const isProd = props.stage === "prod";
    const removal = isProd ? cdk.RemovalPolicy.RETAIN : cdk.RemovalPolicy.DESTROY;

    // Optional: ARN of an SNS platform application (FCM credentials) created in the AWS console.
    //   cdk deploy -c platformApplicationArn=arn:aws:sns:REGION:ACCOUNT:app/GCM/streakly
    // Without it the API still works; devices are stored but push is disabled.
    const platformAppArn: string | undefined = this.node.tryGetContext("platformApplicationArn");
    const allowedOrigin: string = this.node.tryGetContext("allowedOrigin") ?? "*";
    const alertEmail: string | undefined = this.node.tryGetContext("alertEmail");

    // dawem-ai (FastAPI RAG service). Deploy-time configuration, never committed:
    //   AI_SERVICE_URL=https://ai.example.com AI_SERVICE_API_KEY=... cdk deploy
    // or  cdk deploy -c aiServiceUrl=https://ai.example.com -c aiServiceApiKey=...
    // Without a URL the AI routes still exist and answer 503 AI_NOT_CONFIGURED.
    const aiServiceUrl: string = this.node.tryGetContext("aiServiceUrl") ?? process.env.AI_SERVICE_URL ?? "";
    const aiServiceApiKey: string = this.node.tryGetContext("aiServiceApiKey") ?? process.env.AI_SERVICE_API_KEY ?? "";
    const geminiApiKey: string = this.node.tryGetContext("geminiApiKey") ?? process.env.GEMINI_API_KEY ?? "";
    const geminiModel: string =
      this.node.tryGetContext("geminiModel") ?? process.env.GEMINI_MODEL ?? "gemini-3.5-flash-lite";
    const groqApiKey: string = this.node.tryGetContext("groqApiKey") ?? process.env.GROQ_API_KEY ?? "";
    const openrouterApiKey: string =
      this.node.tryGetContext("openrouterApiKey") ?? process.env.OPENROUTER_API_KEY ?? "";
    const activeLlmProvider: string =
      this.node.tryGetContext("activeLlmProvider") ?? process.env.ACTIVE_LLM_PROVIDER ?? "auto";

    cdk.Tags.of(this).add("Project", "Streakly");
    cdk.Tags.of(this).add("Stage", props.stage);
    cdk.Tags.of(this).add("ManagedBy", "AWS-CDK");

    // ---- Identity ----
    const userPool = new cognito.UserPool(this, "UserPool", {
      selfSignUpEnabled: true,
      signInAliases: { email: true },
      autoVerify: { email: true },
      accountRecovery: cognito.AccountRecovery.EMAIL_ONLY,
      passwordPolicy: { minLength: 8, requireDigits: true, requireLowercase: true },
      removalPolicy: removal,
    });
    const userPoolClient = userPool.addClient("MobileClient", {
      // SRP for the app. Password auth is enabled outside prod only, so a dev token for DEV_AUTH_TOKEN can
      // be fetched with `aws cognito-idp initiate-auth --auth-flow USER_PASSWORD_AUTH` (see README).
      authFlows: { userSrp: true, userPassword: !isProd },
      generateSecret: false, // public mobile client
    });

    // ---- Data ----
    const table = new dynamodb.Table(this, "Table", {
      partitionKey: { name: "PK", type: dynamodb.AttributeType.STRING },
      sortKey: { name: "SK", type: dynamodb.AttributeType.STRING },
      billingMode: dynamodb.BillingMode.PAY_PER_REQUEST,
      pointInTimeRecoverySpecification: { pointInTimeRecoveryEnabled: isProd },
      stream: dynamodb.StreamViewType.NEW_IMAGE, // badges / challenge progress consumer
      removalPolicy: removal,
    });
    // Reminder sweep: users keyed by their chosen local reminder slot (REMIND#HH:mm).
    table.addGlobalSecondaryIndex({
      indexName: "GSI1",
      partitionKey: { name: "GSI1PK", type: dynamodb.AttributeType.STRING },
      sortKey: { name: "GSI1SK", type: dynamodb.AttributeType.STRING },
    });

    // Private learning-material bucket (used by the RAG phase).
    const filesBucket = new s3.Bucket(this, "LearningFiles", {
      blockPublicAccess: s3.BlockPublicAccess.BLOCK_ALL,
      encryption: s3.BucketEncryption.S3_MANAGED,
      enforceSSL: true,
      cors: [
        {
          allowedMethods: [s3.HttpMethods.GET, s3.HttpMethods.PUT, s3.HttpMethods.POST],
          allowedOrigins: [allowedOrigin],
          allowedHeaders: ["*"],
        },
      ],
      removalPolicy: removal,
      autoDeleteObjects: !isProd,
    });

    // --- Phase 2: AI Plan Queues ---
    const aiPlanDlq = new sqs.Queue(this, "AiPlanDlq", {
      enforceSSL: true,
    });

    const aiPlanQueue = new sqs.Queue(this, "AiPlanQueue", {
      enforceSSL: true,
      visibilityTimeout: cdk.Duration.seconds(300), // وقت طويل عشان الـ AI بياخد وقت
      deadLetterQueue: {
        maxReceiveCount: 3,
        queue: aiPlanDlq,
      },
    });

    // --- Phase 2: Push Notifications Retry Queues ---
    const pushRetryDlq = new sqs.Queue(this, "PushRetryDlq", {
      enforceSSL: true,
    });

    const pushRetryQueue = new sqs.Queue(this, "PushRetryQueue", {
      enforceSSL: true,
      visibilityTimeout: cdk.Duration.seconds(30),
      deadLetterQueue: {
        maxReceiveCount: 5,
        queue: pushRetryDlq,
      },
    });

    // ---- Compute ----
    const backendRoot = path.join(__dirname, "..", "..", "backend");
    const fn = (name: string, entry: string, exportName: string, extra: Partial<lambda.FunctionOptions> = {}) =>
      new NodejsFunction(this, name, {
        entry: path.join(backendRoot, entry),
        handler: exportName,
        runtime: lambda.Runtime.NODEJS_24_X,
        memorySize: 256,
        timeout: cdk.Duration.seconds(10),
        tracing: lambda.Tracing.ACTIVE,
        environment: { TABLE_NAME: table.tableName, PLATFORM_APP_ARN: platformAppArn ?? "" },
        projectRoot: backendRoot,
        depsLockFilePath: path.join(backendRoot, "package-lock.json"),
        bundling: { minify: true, sourceMap: true },
        logGroup: new logs.LogGroup(this, `${name}Logs`, {
          retention: logs.RetentionDays.ONE_MONTH,
          removalPolicy: removal,
        }),
        ...extra,
      });

    const profileGet = fn("ProfileGet", "functions/profile/handler.ts", "get");
    const profilePut = fn("ProfilePut", "functions/profile/handler.ts", "put");
    const goalsCreate = fn("GoalsCreate", "functions/goals/handler.ts", "create");
    const goalsList = fn("GoalsList", "functions/goals/handler.ts", "list");
    const goalsGet = fn("GoalsGet", "functions/goals/handler.ts", "get");
    const tasksCreate = fn("TasksCreate", "functions/tasks/handler.ts", "create");
    const tasksComplete = fn("TasksComplete", "functions/tasks/handler.ts", "complete");
    const readToday = fn("ReadToday", "functions/read/handler.ts", "today");
    const readStreak = fn("ReadStreak", "functions/read/handler.ts", "streak");
    const readXp = fn("ReadXp", "functions/read/handler.ts", "xp");
    const readBadges = fn("ReadBadges", "functions/read/handler.ts", "badges");
    const challengesCreate = fn("ChallengesCreate", "functions/challenges/handler.ts", "create");
    const challengesJoin = fn("ChallengesJoin", "functions/challenges/handler.ts", "join");
    const challengesList = fn("ChallengesList", "functions/challenges/handler.ts", "list");
    const devicesRegister = fn("DevicesRegister", "functions/devices/handler.ts", "register");
    const devicesUnregister = fn("DevicesUnregister", "functions/devices/handler.ts", "unregister");
    // ---- Dawem AI FastAPI Service (Serverless Python 3.12 Lambda + HTTPS Function URL) ----
    const dawemAiRoot = path.join(__dirname, "..", "..", "dawem-ai");
    const reqFile = path.join(dawemAiRoot, "requirements-lambda.txt");
    const dawemAiCode = lambda.Code.fromAsset(dawemAiRoot, {
      exclude: [
        ".venv/**",
        "venv/**",
        ".chroma/**",
        "__pycache__/**",
        "*.pyc",
        ".pytest_cache/**",
        "tests/**",
        "web_dist/**",
        "*.db",
        "*.sqlite3",
        ".env",
        ".env.*",
      ],
      bundling: {
        image: lambda.Runtime.PYTHON_3_12.bundlingImage,
        local: {
          tryBundle(outputDir: string): boolean {
            if (process.env.JEST_WORKER_ID) {
              fs.copyFileSync(path.join(dawemAiRoot, "lambda_handler.py"), path.join(outputDir, "lambda_handler.py"));
              return true;
            }
            const reqHash = crypto.createHash("sha256").update(fs.readFileSync(reqFile)).digest("hex").slice(0, 16);
            const cacheDir = path.join(__dirname, "..", ".lambda-py-cache", reqHash);
            const marker = path.join(cacheDir, ".complete");
            if (!fs.existsSync(marker)) {
              fs.rmSync(cacheDir, { recursive: true, force: true });
              fs.mkdirSync(cacheDir, { recursive: true });
              const pyCandidates = process.platform === "win32" ? ["python", "py"] : ["python3", "python"];
              let installed = false;
              for (const pyCmd of pyCandidates) {
                try {
                  execFileSync(
                    pyCmd,
                    [
                      "-m",
                      "pip",
                      "install",
                      "--platform",
                      "manylinux2014_x86_64",
                      "--platform",
                      "manylinux_2_17_x86_64",
                      "--platform",
                      "manylinux_2_28_x86_64",
                      "--implementation",
                      "cp",
                      "--python-version",
                      "3.12",
                      "--only-binary=:all:",
                      "--target",
                      cacheDir,
                      "-q",
                      "-r",
                      reqFile,
                    ],
                    { stdio: "inherit" }
                  );
                  installed = true;
                  break;
                } catch {
                  // try next Python binary candidate
                }
              }
              if (!installed) return false;
              fs.writeFileSync(marker, "ok");
            }
            fs.cpSync(cacheDir, outputDir, {
              recursive: true,
              filter: (src) => path.basename(src) !== ".complete",
            });
            fs.cpSync(path.join(dawemAiRoot, "dawem_ai"), path.join(outputDir, "dawem_ai"), {
              recursive: true,
              filter: (src) => !src.includes("__pycache__") && !src.endsWith(".pyc"),
            });
            fs.copyFileSync(path.join(dawemAiRoot, "lambda_handler.py"), path.join(outputDir, "lambda_handler.py"));
            return true;
          },
        },
      },
    });

    const dawemAiService = new lambda.Function(this, "DawemAiService", {
      runtime: lambda.Runtime.PYTHON_3_12,
      architecture: lambda.Architecture.X86_64,
      code: dawemAiCode,
      handler: "lambda_handler.handler",
      memorySize: 1024,
      timeout: cdk.Duration.minutes(2),
      tracing: lambda.Tracing.ACTIVE,
      environment: {
        VERCEL: "1",
        STORAGE_BACKEND: "aws",
        DYNAMODB_TABLE: table.tableName,
        FILES_BUCKET: filesBucket.bucketName,
        ACTIVE_LLM_PROVIDER: activeLlmProvider,
        GEMINI_API_KEY: geminiApiKey,
        GEMINI_MODEL: geminiModel,
        GROQ_API_KEY: groqApiKey,
        OPENROUTER_API_KEY: openrouterApiKey,
        DAWEM_AI_API_KEY: aiServiceApiKey,
        EMBEDDER_BACKEND: "gemini",
        RELEVANCE_THRESHOLD: "0.15",
        CHUNK_STORE_BACKEND: "sqlite",
        LOCAL_DB_PATH: "/tmp/dawem_local.db",
        CHUNKS_DB_PATH: "/tmp/dawem_chunks.db",
        DAWEM_CORS_ORIGINS: allowedOrigin,
        DAWEM_S3_ALLOWED_BUCKETS: filesBucket.bucketName,
      },
      logGroup: new logs.LogGroup(this, "DawemAiServiceLogs", {
        retention: logs.RetentionDays.ONE_MONTH,
        removalPolicy: removal,
      }),
    });
    table.grantReadWriteData(dawemAiService);
    filesBucket.grantReadWrite(dawemAiService);

    const dawemAiFunctionUrl = dawemAiService.addFunctionUrl({
      authType: lambda.FunctionUrlAuthType.NONE,
    });
    const effectiveAiServiceUrl = aiServiceUrl || dawemAiFunctionUrl.url;

    // ---- AI proxy / orchestration (calls dawem-ai, persists plans, files and quizzes) ----
    // HTTP APIs cut integrations off at 30 s: the AI client gives up at 25 s and the Lambda at 29 s.
    const aiEnv = {
      TABLE_NAME: table.tableName,
      PLATFORM_APP_ARN: platformAppArn ?? "",
      AI_SERVICE_URL: effectiveAiServiceUrl,
      AI_SERVICE_API_KEY: aiServiceApiKey,
      AI_TIMEOUT_MS: "25000",
      FILES_BUCKET: filesBucket.bucketName,
    };
    const aiFn = (name: string, exportName: string) =>
      fn(name, "functions/ai/handler.ts", exportName, {
        timeout: cdk.Duration.seconds(29),
        memorySize: 512,
        environment: aiEnv,
      });
    const filesIndex = aiFn("FilesIndex", "indexFile");
    const filesIndexS3 = aiFn("FilesIndexS3", "indexS3");
    const filesIndexNotes = aiFn("FilesIndexNotes", "indexNotes");
    const filesList = aiFn("FilesList", "listFiles");
    const filesDelete = aiFn("FilesDelete", "deleteFile");
    const plansGenerate = aiFn("PlansGenerate", "generatePlan");
    const quizzesGenerate = aiFn("QuizzesGenerate", "generateQuiz");
    const quizzesSubmit = aiFn("QuizzesSubmit", "submitQuiz");
    const aiFunctions = [
      filesIndex,
      filesIndexS3,
      filesIndexNotes,
      filesList,
      filesDelete,
      plansGenerate,
      quizzesGenerate,
      quizzesSubmit,
    ];

    const streamConsumer = fn("StreamConsumer", "functions/stream/handler.ts", "handler", {
      timeout: cdk.Duration.seconds(30),
    });
    const reminders = fn("Reminders", "functions/reminders/handler.ts", "handler", {
      timeout: cdk.Duration.minutes(2),
      memorySize: 512,
    });

    // Least privilege per function.
    table.grantReadWriteData(profilePut);
    table.grantReadData(profileGet);
    table.grantWriteData(goalsCreate);
    table.grantReadData(goalsList);
    table.grantReadData(goalsGet);
    table.grantReadWriteData(tasksCreate);
    table.grantReadWriteData(tasksComplete);
    [readToday, readStreak, readXp, readBadges].forEach((f) => table.grantReadData(f));
    [challengesCreate, challengesJoin].forEach((f) => table.grantReadWriteData(f));
    table.grantReadData(challengesList);
    [devicesRegister, devicesUnregister].forEach((f) => table.grantReadWriteData(f));
    [filesIndex, filesIndexS3, filesIndexNotes, filesDelete, quizzesGenerate].forEach((f) => table.grantWriteData(f));
    table.grantReadData(filesList);
    [plansGenerate, quizzesSubmit].forEach((f) => table.grantReadWriteData(f));
    // dawem-ai reads uploads straight from S3 (POST /files/index-s3), so the Lambdas need no bucket access.
    table.grantReadWriteData(streamConsumer);
    table.grantReadWriteData(reminders); // reads GSI1 + goals/tasks, writes lastReminderDate / device state
    reminders.addToRolePolicy(
      new iam.PolicyStatement({ actions: ["dynamodb:Query"], resources: [`${table.tableArn}/index/GSI1`] })
    );

    // SNS: register/refresh/delete endpoints and publish reminders (only when push is configured).
    if (platformAppArn) {
      const endpointArns = platformAppArn.replace(":app/", ":endpoint/") + "/*";
      devicesRegister.addToRolePolicy(
        new iam.PolicyStatement({
          actions: ["sns:CreatePlatformEndpoint"],
          resources: [platformAppArn],
        })
      );
      devicesRegister.addToRolePolicy(
        new iam.PolicyStatement({
          actions: ["sns:GetEndpointAttributes", "sns:SetEndpointAttributes"],
          resources: [endpointArns],
        })
      );
      devicesUnregister.addToRolePolicy(
        new iam.PolicyStatement({ actions: ["sns:DeleteEndpoint"], resources: [endpointArns] })
      );
      reminders.addToRolePolicy(
        new iam.PolicyStatement({ actions: ["sns:Publish"], resources: [endpointArns] })
      );
    }

    // ---- Streams: badges + challenge progress ----
    const streamDlq = new sqs.Queue(this, "StreamDlq", {
      retentionPeriod: cdk.Duration.days(14),
      enforceSSL: true,
      removalPolicy: removal,
    });
    streamConsumer.addEventSource(
      new DynamoEventSource(table, {
        startingPosition: lambda.StartingPosition.TRIM_HORIZON,
        batchSize: 25,
        bisectBatchOnError: true,
        retryAttempts: 5,
        reportBatchItemFailures: true,
        onFailure: new SqsDlq(streamDlq),
        // Only new Completion items reach the Lambda; everything else is dropped before invocation.
        filters: [
          lambda.FilterCriteria.filter({
            eventName: lambda.FilterRule.isEqual("INSERT"),
            dynamodb: { NewImage: { entity: { S: lambda.FilterRule.isEqual("Completion") } } },
          }),
        ],
      })
    );

    // ---- Reminder schedule: every 15 minutes ----
    new events.Rule(this, "ReminderSchedule", {
      schedule: events.Schedule.rate(cdk.Duration.minutes(15)),
      targets: [new targets.LambdaFunction(reminders, { retryAttempts: 1 })],
    });

    // ---- API ----
    const api = new apigw.HttpApi(this, "Api", {
      apiName: `streakly-${props.stage}`,
      corsPreflight: {
        allowOrigins: [allowedOrigin],
        allowMethods: [
          apigw.CorsHttpMethod.GET,
          apigw.CorsHttpMethod.POST,
          apigw.CorsHttpMethod.PUT,
          apigw.CorsHttpMethod.DELETE,
        ],
        allowHeaders: ["authorization", "content-type"],
      },
    });
    const authorizer = new HttpUserPoolAuthorizer("CognitoAuth", userPool, {
      userPoolClients: [userPoolClient],
    });
    const route = (p: string, m: apigw.HttpMethod, f: lambda.IFunction) =>
      api.addRoutes({
        path: p,
        methods: [m],
        integration: new HttpLambdaIntegration(`${m}${p}`.replace(/\W/g, ""), f),
        authorizer,
      });
    const { GET, POST, PUT, DELETE } = apigw.HttpMethod;

    route("/me", GET, profileGet);
    route("/me", PUT, profilePut);
    route("/goals", POST, goalsCreate);
    route("/goals", GET, goalsList);
    route("/goals/{goalId}", GET, goalsGet);
    route("/goals/{goalId}/tasks", POST, tasksCreate);
    route("/tasks/today", GET, readToday);
    route("/tasks/{taskId}/complete", POST, tasksComplete);
    route("/streak", GET, readStreak);
    route("/xp", GET, readXp);
    route("/badges", GET, readBadges);
    route("/challenges", POST, challengesCreate);
    route("/challenges", GET, challengesList);
    route("/challenges/{challengeId}/join", POST, challengesJoin);
    route("/files/index", POST, filesIndex);
    route("/files/index-s3", POST, filesIndexS3);
    route("/files/index-notes", POST, filesIndexNotes);
    route("/files", GET, filesList);
    route("/files/{fileId}", DELETE, filesDelete);
    route("/plans/generate", POST, plansGenerate);
    route("/quizzes/generate", POST, quizzesGenerate);
    route("/quizzes/{quizId}/submit", POST, quizzesSubmit);
    route("/devices/{deviceId}", PUT, devicesRegister);
    route("/devices/{deviceId}", DELETE, devicesUnregister);

    // Throttle to produce 429s instead of unbounded cost, and enable access logging.
    const defaultStage = api.defaultStage?.node.defaultChild as apigw.CfnStage | undefined;
    if (defaultStage) {
      defaultStage.defaultRouteSettings = { throttlingBurstLimit: 50, throttlingRateLimit: 25 };
      const apiAccessLogs = new logs.LogGroup(this, "ApiAccessLogs", {
        retention: logs.RetentionDays.ONE_MONTH,
        removalPolicy: removal,
      });
      defaultStage.accessLogSettings = {
        destinationArn: apiAccessLogs.logGroupArn,
        format: JSON.stringify({
          requestId: "$context.requestId",
          ip: "$context.identity.sourceIp",
          method: "$context.httpMethod",
          path: "$context.path",
          status: "$context.status",
          latency: "$context.responseLatency",
          error: "$context.error.message",
        }),
      };
    }

    // ---- Observability ----
    const completeErrorsAlarm = new cw.Alarm(this, "CompleteErrors", {
      metric: tasksComplete.metricErrors({ period: cdk.Duration.minutes(5) }),
      threshold: 3,
      evaluationPeriods: 1,
      alarmDescription: "Task completion Lambda is erroring",
    });
    const streamDlqAlarm = new cw.Alarm(this, "StreamDlqNotEmpty", {
      metric: streamDlq.metricApproximateNumberOfMessagesVisible({ period: cdk.Duration.minutes(5) }),
      threshold: 1,
      evaluationPeriods: 1,
      alarmDescription: "Badge / challenge records failed repeatedly and landed in the DLQ",
    });
    const reminderErrorsAlarm = new cw.Alarm(this, "ReminderErrors", {
      metric: reminders.metricErrors({ period: cdk.Duration.minutes(15) }),
      threshold: 1,
      evaluationPeriods: 2,
      alarmDescription: "Reminder sweep is failing",
    });

    new StreaklyObservability(this, "Observability", {
      stage: props.stage,
      api,
      table,
      streamDlq,
      functions: [
        profileGet,
        profilePut,
        goalsCreate,
        goalsList,
        goalsGet,
        tasksCreate,
        tasksComplete,
        readToday,
        readStreak,
        readXp,
        readBadges,
        challengesCreate,
        challengesJoin,
        challengesList,
        devicesRegister,
        devicesUnregister,
        ...aiFunctions,
        dawemAiService,
        streamConsumer,
        reminders,
      ],
      alarms: [completeErrorsAlarm, streamDlqAlarm, reminderErrorsAlarm],
      alertEmail,
    });

    // ---- Outputs ----
    new cdk.CfnOutput(this, "ApiUrl", { value: api.apiEndpoint });
    new cdk.CfnOutput(this, "AiServiceUrl", { value: effectiveAiServiceUrl });
    new cdk.CfnOutput(this, "UserPoolId", { value: userPool.userPoolId });
    new cdk.CfnOutput(this, "UserPoolClientId", { value: userPoolClient.userPoolClientId });
    new cdk.CfnOutput(this, "FilesBucket", { value: filesBucket.bucketName });
    new cdk.CfnOutput(this, "AiConfigured", { value: geminiApiKey || groqApiKey || openrouterApiKey || aiServiceUrl ? "yes" : "no" });
    new cdk.CfnOutput(this, "PushConfigured", { value: platformAppArn ? "yes" : "no" });
  }
}