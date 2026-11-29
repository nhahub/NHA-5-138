<div align="center">
  <img src="dawem/assets/images/dawem_logo.png" alt="Dawem Logo" width="120" />
  <h1>Dawem — Build. Learn. Stay Consistent.</h1>
  <p>
    <strong>AI-powered study roadmap &amp; habit consistency platform</strong><br />
    Turn any PDF, lecture notes, or learning goal into a structured daily plan with paired topics, interactive quizzes, XP, and streaks.
  </p>

  <p>
    <a href="https://dawem-app.vercel.app"><img src="https://img.shields.io/badge/Live%20App-dawem--app.vercel.app-5B50E6?style=for-the-badge&logo=vercel&logoColor=white" alt="Live App" /></a>
    <a href="https://github.com/MohamedElmengah/dawem-app/releases/latest/download/dawem-android.apk"><img src="https://img.shields.io/badge/Download-Android%20APK-3DDC84?style=for-the-badge&logo=android&logoColor=white" alt="Download Android APK" /></a>
    <img src="https://img.shields.io/badge/Flutter-3.x-02569B?style=for-the-badge&logo=flutter&logoColor=white" alt="Flutter" />
    <img src="https://img.shields.io/badge/FastAPI-Python%203.11+-009688?style=for-the-badge&logo=fastapi&logoColor=white" alt="FastAPI" />
  </p>
</div>

---

## Live App & Mobile Installation

- **Direct Android APK Download:** [**Download `dawem-android.apk`**](https://github.com/MohamedElmengah/dawem-app/releases/latest/download/dawem-android.apk) (or visit the [Releases](https://github.com/MohamedElmengah/dawem-app/releases) section on the right) to install Dawem directly on any Android phone.
- **Web & Mobile PWA:** Open [https://dawem-app.vercel.app](https://dawem-app.vercel.app) on **Android** or **iPhone** and tap **Add to Home Screen** to install Dawem as a full-screen mobile app.

---

## What Dawem Does

Most learners lose momentum when facing large books or unstructured topics. **Dawem** solves this by combining **RAG-grounded AI study planning** with **daily consistency mechanics**:

- **Grounded RAG & Open-Topic AI Plans**
  - Upload a `.pdf`, `.txt`, or `.md` file (or paste notes) to generate a study plan grounded strictly in your material with page/source citations.
  - Or create a goal without attaching a file and let the AI design a tailored, progressive curriculum from scratch.
- **Daily Topic + Quiz Pairing**
  - Every day in the roadmap pairs **1 focused study topic** with **1 interactive quiz** (multiple-choice + active recall) within your daily time budget.
- **Sequential Unlocking & Midnight Streaks**
  - Topics and quizzes unlock step-by-step in order—completing today's topic unlocks today's quiz, while the next day unlocks after midnight so your streak reflects real daily consistency.
- **Gamification & Social Challenges**
  - Earn **XP**, level up, track your **Day Streak** and longest streak, join social challenges, and climb leaderboards.
- **Bilingual & Responsive UI**
  - Full **English** and **Arabic** support, **Dark & Light** themes, custom profile avatars, welcome notifications, and an adaptive layout for both mobile screens and desktop web.
- **Resilient Multi-Provider AI Fallback**
  - Automatic failover across **Gemini**, **Groq**, and **OpenRouter** (`ACTIVE_LLM_PROVIDER=auto`) so plan and quiz generation stay reliable.

---

## Architecture

```mermaid
flowchart LR
    U["Mobile App / Web PWA (Flutter)"] -->|HTTPS REST| API["FastAPI Service (dawem-ai)"]
    API --> AUTH["Local Auth & State (SQLite + Client Cache)"]
    API --> RAG["Ingestion & Retrieval (Chunker + Embeddings + Vector Store)"]
    API --> LLM["AI Pipelines (Gemini -> Groq -> OpenRouter)"]
```

| Layer | Technology | Purpose |
|---|---|---|
| **Mobile & Web UI** | Flutter, Provider, Google Fonts | Cross-platform Android, iOS, and Web PWA interface |
| **AI & API Backend** | Python 3.11+, FastAPI, Pydantic | Grounded study plans, quiz generation, grading, and auth/state |
| **Embeddings & RAG** | `sentence-transformers` + ChromaDB (local) / Gemini Embeddings + SQLite (cloud) | Per-user isolated document indexing and semantic retrieval |
| **Cloud Hosting & CI** | Vercel Serverless + GitHub Actions | Zero-cost cloud hosting and automated Android APK builds |

---

## Repository Structure

```text
.
├── api/                     # Vercel ASGI entrypoint
├── public/                  # Compiled Flutter Web PWA assets
├── vercel.json              # Serverless routing and bundle configuration
├── requirements.txt         # Lightweight cloud Python dependencies
├── .github/workflows/       # GitHub Actions CI for Android APK releases
└── dawem/
    ├── lib/                 # Flutter app (features, theme, providers, network)
    ├── android/             # Android project configuration & launcher icons
    ├── test/                # Flutter unit & widget tests
    └── dawem-ai/            # FastAPI RAG backend, LLM providers, & pytest suite
```

---

## Running Locally

### 1. Start the AI Backend (`dawem-ai`)
```bash
cd dawem/dawem-ai
pip install -r requirements.txt
cp .env.example .env   # Add GEMINI_API_KEY / GROQ_API_KEY / OPENROUTER_API_KEY
uvicorn dawem_ai.api.app:app --host 0.0.0.0 --port 8000
```

### 2. Run the Flutter App
```bash
cd dawem
cp .env.example .env   # Configure AI_BASE_URL (default: http://localhost:8000)
flutter pub get
flutter run -d chrome --dart-define-from-file=.env
```

### 3. Build an Android APK Locally (requires Android SDK)
```bash
cd dawem
flutter build apk --release \
  --dart-define=API_MODE=demo \
  --dart-define=AI_BASE_URL=https://dawem-app.vercel.app \
  --dart-define=TIMEZONE=Africa/Cairo
```

---

## Running Tests

```bash
# Backend tests (offline)
cd dawem/dawem-ai
python -m pytest

# Flutter static analysis & tests
cd dawem
flutter analyze
flutter test
```
