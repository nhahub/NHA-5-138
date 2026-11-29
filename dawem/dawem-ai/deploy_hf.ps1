# Deploy Dawem (Web PWA + AI Backend) to Hugging Face Spaces (Free 16GB RAM Docker Space)
# Usage:
#   1) Run `hf auth login` once (paste a Hugging Face Write token)
#   2) Run `.\deploy_hf.ps1 -SpaceRepo "<your-hf-username>/dawem"`
param(
    [Parameter(Mandatory = $true)]
    [string]$SpaceRepo
)

$ErrorActionPreference = "Stop"

Write-Host "1/3 Creating Docker Space '$SpaceRepo' (if needed)..."
hf repo create $SpaceRepo --repo-type space --space-sdk docker --exist-ok

Write-Host "2/3 Uploading dawem-ai + web_dist bundle (excluding .env, databases, caches)..."
hf upload $SpaceRepo . . --repo-type space `
    --exclude ".env" --exclude ".env.*" --exclude ".chroma/**" --exclude "*.db" `
    --exclude "*.sqlite3" --exclude "__pycache__/**" --exclude ".pytest_cache/**" `
    --exclude "tests/**" --exclude "test.py" --exclude "venv/**" --exclude ".venv/**" `
    --exclude "1786d762-*" --exclude "v"

Write-Host "3/3 Done! Now add your API keys in Hugging Face Space Settings -> Variables and secrets:"
Write-Host "    GEMINI_API_KEY, GROQ_API_KEY, OPENROUTER_API_KEY, ACTIVE_LLM_PROVIDER=auto"
Write-Host "    App URL: https://$($SpaceRepo.Replace('/', '-').ToLower()).hf.space"
