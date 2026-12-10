/** Credential-free atomic rename acceptance; also run inside the Android guest. */
import assert from 'node:assert/strict';
import {mkdtempSync, rmSync, writeFileSync, readFileSync, renameSync, existsSync, mkdirSync, symlinkSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

export function verifyRenames(base = tmpdir()) {
  const root = mkdtempSync(join(base, 'ccg-rename-'));
  const previous = process.cwd();
  const cases = [];
  const file = name => join(root, name);
  try {
    writeFileSync(file('source'), 'first', {mode:0o600});
    renameSync(file('source'), file('destination'));
    assert.equal(existsSync(file('source')), false);
    assert.equal(readFileSync(file('destination'), 'utf8'), 'first');
    cases.push('new-destination');

    writeFileSync(file('source'), 'replacement', {mode:0o600});
    renameSync(file('source'), file('destination'));
    assert.equal(existsSync(file('source')), false);
    assert.equal(readFileSync(file('destination'), 'utf8'), 'replacement');
    cases.push('replace-existing');

    renameSync(file('destination'), file('destination'));
    assert.equal(readFileSync(file('destination'), 'utf8'), 'replacement');
    cases.push('same-path');

    process.chdir(root);
    renameSync('destination', 'relative');
    assert.equal(readFileSync('relative', 'utf8'), 'replacement');
    cases.push('relative-path');

    assert.throws(() => renameSync('missing-source', 'relative'), error => error.code === 'ENOENT');
    assert.equal(readFileSync('relative', 'utf8'), 'replacement');
    cases.push('missing-source-preserves-target');

    writeFileSync('referent', 'keep-referent');
    symlinkSync('referent', 'link-target');
    renameSync('relative', 'link-target');
    assert.equal(readFileSync('link-target', 'utf8'), 'replacement');
    assert.equal(readFileSync('referent', 'utf8'), 'keep-referent');
    cases.push('replace-symlink-not-referent');

    mkdirSync('original-directory');
    process.chdir('original-directory');
    renameSync(file('original-directory'), file('renamed-directory'));
    writeFileSync('inside', 'cwd-preserved');
    assert.equal(readFileSync(file('renamed-directory/inside'), 'utf8'), 'cwd-preserved');
    cases.push('rename-current-directory');
    return {ok:true, cases};
  } finally {
    process.chdir(previous);
    rmSync(root, {recursive:true, force:true});
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  console.log(JSON.stringify(verifyRenames(process.argv[2])));
}
