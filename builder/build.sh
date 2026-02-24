#!/bin/bash
set -euo pipefail
source /root/.nvm/nvm.sh

echo "========================================"
echo " Deploy Platform — Build Container"
echo "========================================"
echo "REPO   : $REPO_URL"
echo "BRANCH : $BRANCH"
echo "========================================"

WORKSPACE=/workspace
OUTPUT=/output

# ── 1. CLONE ─────────────────────────────────────────────────────────────────
echo ""
echo ">>> [1/5] Cloning repository..."
rm -rf "$WORKSPACE"
git clone --depth=1 --branch "$BRANCH" "$REPO_URL" "$WORKSPACE" 2>&1 || {
  echo "ERROR: git clone failed. Check repo URL and branch name."
  exit 1
}
cd "$WORKSPACE"
echo "Cloned. Top-level files:"
ls -1

# ── 2. DETECT NODE VERSION ───────────────────────────────────────────────────
echo ""
echo ">>> [2/5] Detecting Node version..."

NODE_VERSION=""

if [ -f ".nvmrc" ]; then
  NODE_VERSION=$(cat .nvmrc | tr -d '[:space:]')
  echo "Found .nvmrc → $NODE_VERSION"
fi

if [ -z "$NODE_VERSION" ] && [ -f "package.json" ]; then
  NODE_VERSION=$(node -e "
    try {
      const p = require('./package.json');
      const v = (p.engines && p.engines.node) || '';
      const v_match = v.match(/(\d+)/);
      if (v_match) console.log(v_match[1]);
    } catch(e) {}
  " 2>/dev/null || echo "")
  [ -n "$NODE_VERSION" ] && echo "Found engines.node in package.json → $NODE_VERSION"
fi

if [ -n "$NODE_VERSION" ]; then
  echo "Switching to Node $NODE_VERSION..."
  nvm install "$NODE_VERSION" 2>&1 || nvm install lts 2>&1
  nvm use "$NODE_VERSION" 2>&1 || true
else
  echo "No version specified — using Node 20"
  nvm use 20
fi

echo "Active: $(node --version)  npm: $(npm --version)"

# ── 3. DETECT FRAMEWORK ──────────────────────────────────────────────────────
echo ""
echo ">>> [3/5] Detecting framework..."

FRAMEWORK="html"
BUILD_CMD=""
OUTPUT_DIR=""

has_dep() {
  node -e "
    try {
      const p = require('./package.json');
      const all = Object.assign({}, p.dependencies||{}, p.devDependencies||{});
      process.exit(all['$1'] ? 0 : 1);
    } catch(e) { process.exit(1); }
  " 2>/dev/null
}

if [ -f "package.json" ]; then
  if has_dep "next"; then
    FRAMEWORK="next"
    BUILD_CMD="npm run build"
    # Check if next.config sets output: 'export'
    HAS_EXPORT=$(node -e "
      let c={};
      try { c=require('./next.config.js'); } catch(_) {}
      try { c=require('./next.config.mjs'); } catch(_) {}
      console.log(c.output === 'export' ? 'yes' : 'no');
    " 2>/dev/null || echo "no")
    [ "$HAS_EXPORT" = "yes" ] && OUTPUT_DIR="out" || OUTPUT_DIR="out"
    BUILD_CMD="npm run build"
  elif has_dep "vite"; then
    FRAMEWORK="vite"; BUILD_CMD="npm run build"; OUTPUT_DIR="dist"
  elif has_dep "@angular/core"; then
    FRAMEWORK="angular"; BUILD_CMD="npm run build -- --configuration production"
    PROJECT=$(node -e "
      try { const a=require('./angular.json'); console.log(Object.keys(a.projects)[0]||''); }
      catch(e){console.log('');}
    " 2>/dev/null)
    OUTPUT_DIR="dist/${PROJECT}/browser"
    [ -z "$PROJECT" ] && OUTPUT_DIR="dist"
  elif has_dep "@vue/cli-service" || has_dep "vue-cli-service"; then
    FRAMEWORK="vue"; BUILD_CMD="npm run build"; OUTPUT_DIR="dist"
  elif has_dep "react-scripts"; then
    FRAMEWORK="react-cra"; BUILD_CMD="npm run build"; OUTPUT_DIR="build"
  elif has_dep "ember-cli"; then
    FRAMEWORK="ember"; BUILD_CMD="npm run build"; OUTPUT_DIR="dist"
  else
    FRAMEWORK="generic"
    BUILD_CMD="npm run build"
    OUTPUT_DIR="dist"
  fi
fi

echo "Framework : $FRAMEWORK"
echo "Build cmd : ${BUILD_CMD:-none (pure HTML)}"
echo "Output dir: ${OUTPUT_DIR:-project root}"

# ── 4. INSTALL + BUILD ───────────────────────────────────────────────────────
if [ "$FRAMEWORK" = "html" ]; then
  echo ""
  echo ">>> [4/5] Pure HTML — skipping build step"
  echo ">>> [5/5] Copying project files to output..."
  rsync -av \
    --exclude='node_modules' \
    --exclude='.git' \
    --exclude='*.sh' \
    --exclude='.env*' \
    "$WORKSPACE/" "$OUTPUT/"
  echo ""
  echo "========================================"
  echo " BUILD SUCCESS (HTML)"
  echo "========================================"
  exit 0
fi

echo ""
echo ">>> [4/5] Installing dependencies..."
if [ -f "pnpm-lock.yaml" ]; then
  npm install -g pnpm 2>&1
  pnpm install --frozen-lockfile 2>&1 || pnpm install 2>&1
elif [ -f "yarn.lock" ]; then
  npm install -g yarn 2>&1
  yarn install --frozen-lockfile 2>&1 || yarn install 2>&1
else
  npm ci 2>&1 || npm install 2>&1
fi

echo ""
echo "Running: $BUILD_CMD"
eval "$BUILD_CMD" 2>&1

# ── 5. COPY OUTPUT ───────────────────────────────────────────────────────────
echo ""
echo ">>> [5/5] Locating and copying build output..."

# If expected dir doesn't exist, search for it
if [ -n "$OUTPUT_DIR" ] && [ ! -d "$OUTPUT_DIR" ]; then
  echo "WARNING: '$OUTPUT_DIR' not found — searching..."
  OUTPUT_DIR=""
fi

if [ -z "$OUTPUT_DIR" ]; then
  for dir in dist build out public .next; do
    if [ -d "$dir" ] && [ "$(ls -A $dir)" ]; then
      OUTPUT_DIR="$dir"
      echo "Found output in: $OUTPUT_DIR"
      break
    fi
  done
fi

if [ -z "$OUTPUT_DIR" ] || [ ! -d "$OUTPUT_DIR" ]; then
  echo "ERROR: Could not locate build output directory"
  echo "Workspace contents:"
  ls -la "$WORKSPACE"
  exit 1
fi

# Angular SSR has nested browser/ dir
[ -d "${OUTPUT_DIR}/browser" ] && OUTPUT_DIR="${OUTPUT_DIR}/browser"

cp -r "${OUTPUT_DIR}/." "$OUTPUT/"

echo ""
echo "========================================"
echo " BUILD SUCCESS"
echo " Framework : $FRAMEWORK"
echo " Files     : $(ls $OUTPUT | wc -l) items"
echo "========================================"
ls "$OUTPUT"