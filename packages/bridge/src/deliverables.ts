import { readdir, lstat } from 'node:fs/promises';
import { join, resolve, sep } from 'node:path';

export class Deliverables {
  private paths = new Set<string>();
  private before = new Map<string,string>();
  constructor(private cwd: string, private root = '/output') {}
  private async scan(dir = this.root, files = new Map<string,string>()) {
    for (const entry of await readdir(dir,{withFileTypes:true}).catch(() => [])) {
      if (['.git','node_modules'].includes(entry.name)) continue;
      const path = join(dir,entry.name);
      if (entry.isDirectory()) await this.scan(path,files);
      if (entry.isFile()) {
        const info = await lstat(path).catch(() => undefined);
        if (info) files.set(path,info.mtimeMs + ':' + info.size);
      }
    }
    return files;
  }
  async start() { this.before = await this.scan(); }
  tool(name: unknown, input: Record<string,unknown>) {
    const file = input.file_path ?? input.notebook_path;
    if (typeof file !== 'string' || !['Write','Edit','MultiEdit','NotebookEdit'].includes(String(name))) return;
    const path = resolve(this.cwd,file);
    if (!path.split(/[\\/]/).some(p => p === '.git' || p === 'node_modules')) this.paths.add(path);
  }
  async finish() {
    const paths = new Set<string>();
    for (const [path,stamp] of await this.scan()) if (stamp !== this.before.get(path)) paths.add(path);
    for (const path of this.paths) if ((await lstat(path).catch(() => undefined))?.isFile()) paths.add(path);
    return [...paths].sort((a,b) => Number(b.startsWith(this.root+sep))-Number(a.startsWith(this.root+sep)));
  }
}
