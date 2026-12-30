// Runs outside Neovim. Hash paths as well as bytes to detect renames and removals.
const fs = require('node:fs');
const {createHash} = require('node:crypto');
const platform = process.argv[2];
if (!['ios', 'android'].includes(platform)) throw new Error('Expected ios or android');

const skip = new Set([
  'build', 'DerivedData', 'Pods', 'xcuserdata', 'node_modules', '.git', '.idea',
  '.gradle', '.kotlin', '.cxx', '.externalNativeBuild', '.DS_Store',
  'local.properties', '.xcode.env.local', '.packager.env', '.metro.env',
]);
const ignored = /(?:~|\.sw[opx]|\.xcuserstate|\.iml|\.jsbundle|\.[cm]?[jt]sx?)$/i;
const digest = createHash('sha256');
const pods = createHash('sha256');
const chunk = Buffer.allocUnsafe(128 * 1024);

function add(path) {
  const hash = createHash('sha256');
  const fd = fs.openSync(path, 'r');
  try {
    let count;
    while ((count = fs.readSync(fd, chunk)) > 0) hash.update(chunk.subarray(0, count));
  } finally {
    fs.closeSync(fd);
  }
  const record = JSON.stringify([path, hash.digest('hex')]);
  digest.update(record);
  if (platform === 'ios' && /(?:^|\/)(?:Podfile(?:\.lock|\.properties\.json)?|[^/]+\.podspec(?:\.json)?)$/.test(path)) {
    pods.update(record);
  }
}

function walk(dir) {
  for (const name of fs.readdirSync(dir).sort()) {
    if (skip.has(name) || ignored.test(name)) continue;
    const path = dir + '/' + name;
    const stat = fs.lstatSync(path);
    if (stat.isDirectory()) walk(path);
    else if (stat.isFile() || (stat.isSymbolicLink() && fs.statSync(path).isFile())) add(path);
  }
}

walk(platform);
for (const path of ['cpp', 'shared/cpp']) if (fs.existsSync(path)) walk(path);
if (fs.existsSync('modules')) {
  for (const mod of fs.readdirSync('modules').sort()) {
    for (const sub of [platform, 'cpp']) {
      const path = 'modules/' + mod + '/' + sub;
      if (fs.existsSync(path) && fs.lstatSync(path).isDirectory()) walk(path);
    }
  }
}
if (fs.existsSync('react-native.config.js')) add('react-native.config.js');
process.stdout.write(JSON.stringify({source: digest.digest('hex'), pods: pods.digest('hex')}));
