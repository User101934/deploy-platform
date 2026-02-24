cat > ~/deploy-platform/api/server.js << 'EOF'
const express = require('express');
const { v4: uuidv4 } = require('uuid');
const Docker = require('dockerode');
const path = require('path');
const fs = require('fs');
const { execSync } = require('child_process');

const app = express();
app.use(express.json());

const docker = new Docker({ socketPath: '/var/run/docker.sock' });
const DEPLOYMENTS_DIR = process.env.DEPLOYMENTS_DIR || '/var/deployments';
const LOGS_DIR        = process.env.LOGS_DIR        || '/var/deploy-logs';
const BASE_DOMAIN     = process.env.BASE_DOMAIN     || 'deploy.localhost';
const NGINX_CONF_DIR  = process.env.NGINX_CONF_DIR  || '/etc/nginx/deployments';

const deployments = {};

[DEPLOYMENTS_DIR, LOGS_DIR, NGINX_CONF_DIR].forEach(d => fs.mkdirSync(d, { recursive: true }));

// ---------- Generate nginx config per deployment ----------
function generateNginxConf(subdomain, outputDir) {
  const conf = `server {
    listen 80;
    server_name ${subdomain}.${BASE_DOMAIN};
    root ${outputDir};
    index index.html;
    location / {
        try_files $uri $uri/ /index.html;
    }
    location ~* \\.(js|css|png|jpg|jpeg|gif|ico|svg|woff|woff2)$ {
        expires 1y;
        add_header Cache-Control "public, immutable";
    }
    error_page 404 /index.html;
}\n`;

  fs.writeFileSync(path.join(NGINX_CONF_DIR, `${subdomain}.conf`), conf);
  try {
    execSync('nginx -t && nginx -s reload', { stdio: 'ignore' });
    console.log(`[nginx] Reloaded config for ${subdomain}.${BASE_DOMAIN}`);
  } catch (err) {
    console.error(`[nginx] Reload failed: ${err.message}`);
  }
}

// ---------- Routes ----------
app.post('/deploy', async (req, res) => {
  const { repo_url, branch = 'main' } = req.body;
  if (!repo_url) return res.status(400).json({ error: 'repo_url is required' });

  const deployId  = uuidv4();
  const subdomain = deployId.split('-')[0];
  const outputDir = path.join(DEPLOYMENTS_DIR, deployId);
  const logFile   = path.join(LOGS_DIR, `${deployId}.log`);

  fs.mkdirSync(outputDir, { recursive: true });

  deployments[deployId] = {
    id: deployId,
    repo_url,
    branch,
    status: 'building',
    url: `http://${subdomain}.${BASE_DOMAIN}`,
    subdomain,
    created_at: new Date().toISOString(),
    log_file: logFile,
  };

  res.status(202).json({
    deploy_id: deployId,
    status: 'building',
    url: deployments[deployId].url,
    logs: `/logs/${deployId}`,
  });

  runBuild({ deployId, repo_url, branch, outputDir, logFile, subdomain }).catch(err => {
    deployments[deployId].status = 'failed';
    fs.appendFileSync(logFile, `\nFATAL: ${err.message}\n`);
  });
});

app.get('/deployments',     (req, res) => res.json(Object.values(deployments)));

app.get('/deployments/:id', (req, res) => {
  const d = deployments[req.params.id];
  if (!d) return res.status(404).json({ error: 'Not found' });
  res.json(d);
});

app.get('/logs/:id', (req, res) => {
  const logFile = path.join(LOGS_DIR, `${req.params.id}.log`);
  if (!fs.existsSync(logFile)) return res.status(404).json({ error: 'No logs yet' });
  res.setHeader('Content-Type', 'text/plain');
  res.send(fs.readFileSync(logFile, 'utf8'));
});

app.delete('/deployments/:id', (req, res) => {
  const d = deployments[req.params.id];
  if (!d) return res.status(404).json({ error: 'Not found' });

  fs.rmSync(path.join(DEPLOYMENTS_DIR, req.params.id), { recursive: true, force: true });

  const nginxConf = path.join(NGINX_CONF_DIR, `${d.subdomain}.conf`);
  if (fs.existsSync(nginxConf)) {
    fs.unlinkSync(nginxConf);
    try { execSync('nginx -t && nginx -s reload', { stdio: 'ignore' }); } catch (_) {}
  }

  d.status = 'deleted';
  res.json({ status: 'deleted' });
});

// ---------- Build runner ----------
async function runBuild({ deployId, repo_url, branch, outputDir, logFile, subdomain }) {
  const log = (msg) => {
    const line = `[${new Date().toISOString()}] ${msg}\n`;
    fs.appendFileSync(logFile, line);
    process.stdout.write(line);
  };

  log(`Starting build — repo: ${repo_url}  branch: ${branch}`);
  const containerName = `build-${deployId}`;

  try {
    const container = await docker.createContainer({
      name: containerName,
      Image: 'deploy-builder:latest',
      Env: [
        `REPO_URL=${repo_url}`,
        `BRANCH=${branch}`,
        `DEPLOY_ID=${deployId}`,
      ],
      HostConfig: {
        Binds: [`${outputDir}:/output`],
        NetworkMode: 'bridge',
        Memory: 1024 * 1024 * 1024,   // 1 GB cap
        AutoRemove: false,
      },
    });

    await container.start();
    log('Build container started');

    const logStream = await container.logs({
      stdout: true, stderr: true, follow: true, timestamps: false,
    });

    await new Promise((resolve, reject) => {
      container.modem.demuxStream(
        logStream,
        { write: (chunk) => log(chunk.toString().trimEnd()) },
        { write: (chunk) => log('[ERR] ' + chunk.toString().trimEnd()) }
      );
      logStream.on('end', resolve);
      logStream.on('error', reject);
    });

    const info     = await container.inspect();
    const exitCode = info.State.ExitCode;
    await container.remove({ force: true });

    if (exitCode !== 0) {
      deployments[deployId].status = 'failed';
      log(`Build failed — exit code ${exitCode}`);
      return;
    }

    const files = fs.readdirSync(outputDir);
    if (files.length === 0) {
      deployments[deployId].status = 'failed';
      log('Build produced no output files');
      return;
    }

    generateNginxConf(subdomain, outputDir);

    deployments[deployId].status = 'ready';
    log(`Build succeeded — ${files.length} files deployed`);
    log(`Live at: ${deployments[deployId].url}`);

  } catch (err) {
    deployments[deployId].status = 'failed';
    log(`Build error: ${err.message}`);
    try { await docker.getContainer(containerName).remove({ force: true }); } catch (_) {}
  }
}

const PORT = process.env.PORT || 3000;
app.listen(PORT, () => console.log(`\nDeploy API → http://localhost:${PORT}\n`));
EOF