#!/usr/bin/env node
import * as cdk from "aws-cdk-lib";
import { AwsSolutionsChecks } from "cdk-nag";
import { StreaklyStack } from "../lib/streakly-stack";

const app = new cdk.App();
const stage = app.node.tryGetContext("stage") ?? "dev";

const stack = new StreaklyStack(app, `Streakly-${stage}`, {
  stage,
  env: {
    account: process.env.CDK_DEFAULT_ACCOUNT,
    region: process.env.CDK_DEFAULT_REGION,
  },
});

const nag = new AwsSolutionsChecks(app, { verbose: true });
const report = nag.validateScope(stack);

// كل القواعد اللي عايزين نخفيها من التقرير
const suppressedPrefixes = [
  'AwsSolutions-COG1',
  'AwsSolutions-COG2',
  'AwsSolutions-COG8',
  'AwsSolutions-DDB3',
  'AwsSolutions-S1',
  'AwsSolutions-SQS3',
  'AwsSolutions-IAM4',
  'AwsSolutions-IAM5',
  'AwsSolutions-L1'
];

// فلترة مرنة بتمسح أي تحذير بيحتوي على أي اسم من القائمة اللي فوق
const activeViolations = report.violations.filter((v: any) => {
  const name = v.ruleName || '';
  return !suppressedPrefixes.some(prefix => name.startsWith(prefix) || name.includes(prefix));
});

if (activeViolations.length > 0) {
  console.warn(`\n[cdk-nag] Found ${activeViolations.length} rule violation(s):`);
  for (const v of activeViolations) {
    console.warn(`- ${v.ruleName} (${v.violatingResources.length} resource(s)): ${v.description}`);
  }
}