import { constants } from 'node:fs';
import { open, realpath, readdir, stat } from 'node:fs/promises';
import { isAbsolute, relative, resolve, sep } from 'node:path';
import { BridgeError } from './types.js';

export function contained(root: string, target: string): boolean {
  const rel = relative(root, target); return rel === '' || (!isAbsolute(rel) && rel !== '..' && !rel.startsWith('..' + sep));
}
export async function workspace(cwd: string, root?: string): Promise<string> {
  const actual = await realpath(cwd);
  if (root && !contained(await realpath(root), actual)) throw new BridgeError('PATH_DENIED', 'Workspace is outside configured root', 403);
  if (!(await stat(actual)).isDirectory()) throw new BridgeError('INVALID_WORKSPACE', 'Workspace must be a directory');
  return actual;
}
export async function readWorkspaceFile(cwd: string, path: string, limit = 512 * 1024): Promise<Record<string, unknown>> {
  if (isAbsolute(path) || path.includes('\0') || path.split(/[\\/]/).includes('..')) throw new BridgeError('PATH_DENIED', 'Use a relative workspace path', 403);
  const root = await realpath(cwd), lexical = resolve(root, path || '.');
  const actual = await realpath(lexical);
  if (!contained(root, actual)) throw new BridgeError('PATH_DENIED', 'Path escapes workspace', 403);
  const metadata = await stat(actual);
  if (metadata.isDirectory()) {
    const entries = await readdir(actual, {withFileTypes: true});
    if (entries.length > 1000) throw new BridgeError('DIRECTORY_LIMIT', 'Directory has more than 1000 entries', 413);
    const visible = await Promise.all(entries.map(async entry => {
      const target = await realpath(resolve(actual, entry.name)).catch(() => null);
      if (!target || !contained(root, target)) return null;
      const info = await stat(target);
      return {name: entry.name, path: relative(root, resolve(actual, entry.name)).split(sep).join('/'), isDirectory: info.isDirectory()};
    }));
    return {path, entries: visible.filter(Boolean).sort((a, b) => a!.name.localeCompare(b!.name))};
  }
  if (!metadata.isFile()) throw new BridgeError('FILE_TYPE', 'Only regular files can be read', 400);
  // O_NOFOLLOW blocks a last-component symlink race; canonical containment is checked again after open.
  const handle = await open(actual, constants.O_RDONLY | constants.O_NOFOLLOW);
  try {
    const openedPath = await realpath('/proc/self/fd/' + handle.fd);
    if (!contained(root, openedPath)) throw new BridgeError('PATH_DENIED', 'File moved outside workspace', 403);
    const info = await handle.stat();
    if (!info.isFile()) throw new BridgeError('FILE_TYPE', 'Only regular files can be read');
    if (info.size > limit) throw new BridgeError('FILE_LIMIT', 'File exceeds 512 KiB limit', 413);
    const buffer = Buffer.alloc(limit + 1);
    const {bytesRead} = await handle.read(buffer, 0, buffer.length, 0);
    if (bytesRead > limit) throw new BridgeError('FILE_LIMIT', 'File exceeds 512 KiB limit', 413);
    const data = buffer.subarray(0, bytesRead);
    if (data.includes(0)) throw new BridgeError('BINARY_FILE', 'Binary files are not displayed', 415);
    return {path, content: data.toString('utf8')};
  } finally { await handle.close(); }
}
