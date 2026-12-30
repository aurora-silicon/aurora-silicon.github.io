// install.sh pins one installer release. It must be the one the download
// button offers, and its checksum must be the one of the published file.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';

const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), 'utf8');
const script = read('public/install.sh');
const pinned = (name) => {
  const found = [...script.matchAll(new RegExp(`^\\s*${name}="([^"]+)"$`, 'gm'))];
  assert.equal(found.length, 1, `install.sh must set ${name}="…" exactly once`);
  return found[0][1];
};
const [version, file, sha] = ['version', 'file', 'sha'].map(pinned);
const repository = 'aurora-silicon/aurora-installer';

test('install.sh and the download button give the same installer', () => {
  const button = read('src/config.ts').match(/auroraInstallerUrl\s*=\s*'([^']+)'/)?.[1];
  assert.equal(
    `https://github.com/${repository}/releases/download/v${version}/${file}`,
    button,
    'raise version, file and sha in public/install.sh together with auroraInstallerUrl in src/config.ts',
  );
  assert.match(sha, /^[0-9a-f]{64}$/);
});

// Only for pull requests: a scheduled rebuild must not depend on GitHub's API.
test('the checksum is the one of the published file', { skip: !process.env.CHECK_INSTALLER_RELEASE }, async () => {
  const token = process.env.GITHUB_TOKEN;
  const answer = await fetch(`https://api.github.com/repos/${repository}/releases/tags/v${version}`, {
    headers: token ? { authorization: `Bearer ${token}` } : {},
    signal: AbortSignal.timeout(30_000),
  });
  assert.equal(answer.status, 200, `release v${version} can't be read`);
  const asset = (await answer.json()).assets.find((entry) => entry.name === file);
  assert.ok(asset, `release v${version} has no file ${file}`);
  assert.equal(`sha256:${sha}`, asset.digest);
});
