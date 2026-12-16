import { readFileSync, readdirSync, statSync, writeFileSync, renameSync, rmSync } from 'node:fs';
import { join } from 'node:path';

const validId = id => typeof id === 'string' && /^[a-f0-9-]{36}$/.test(id);
const validSummary = run => run && validId(run.id) && typeof run.question === 'string' &&
  typeof run.createdAt === 'string' && typeof run.status === 'string';

// The sidebar needs titles and dates, not megabytes of model/tool transcripts.
// File stamps invalidate only changed entries; run.json remains authoritative.
export class HistoryStore {
  constructor(directory, { readRun = id => JSON.parse(readFileSync(join(directory, id, 'run.json'), 'utf8')) } = {}) {
    this.directory = directory;
    this.path = join(directory, 'history-index.json');
    this.readRun = readRun;
    this.entries = new Map();
    this.previous = '';
    try {
      const text = readFileSync(this.path, 'utf8');
      const cache = JSON.parse(text);
      if (cache.version === 1 && Array.isArray(cache.entries)) {
        for (const entry of cache.entries) {
          if (validSummary(entry.summary) && Number.isFinite(entry.mtimeMs) && Number.isSafeInteger(entry.size)) {
            this.entries.set(entry.summary.id, entry);
          }
        }
        this.previous = text;
      }
    } catch { /* A missing or damaged cache is rebuilt from saved tasks. */ }
  }

  list({ pinned = new Set(), activeId = null } = {}) {
    const next = new Map();
    const runs = [];
    for (const directory of readdirSync(this.directory, { withFileTypes: true })) {
      if (!directory.isDirectory() || !validId(directory.name)) continue;
      try {
        const stamp = statSync(join(this.directory, directory.name, 'run.json'));
        const cached = this.entries.get(directory.name);
        let entry = cached;
        if (!cached || cached.mtimeMs !== stamp.mtimeMs || cached.size !== stamp.size) {
          const run = this.readRun(directory.name);
          if (!validSummary(run) || run.id !== directory.name) continue;
          const summary = { id: run.id, question: run.title || run.question, ...(run.conversationId ? {conversationId:run.conversationId}:{}), status: run.status, createdAt: run.createdAt,
            mode: run.mode || 'local', workspace: run.workspace || '', teamName: run.team?.name || '' };
          entry = { mtimeMs: stamp.mtimeMs, size: stamp.size, summary };
        }
        next.set(directory.name, entry);
        runs.push({ ...entry.summary,
          status: entry.summary.status === 'running' && activeId !== entry.summary.id ? 'interrupted' : entry.summary.status,
          pinned: pinned.has(entry.summary.id) });
      } catch { /* Incomplete, removed or damaged tasks do not hide other tasks. */ }
    }
    this.entries = next;
    runs.sort((a, b) => Number(b.pinned) - Number(a.pinned) || b.createdAt.localeCompare(a.createdAt));
    const visible = runs.slice(0, 60);
    const content = JSON.stringify({ version: 1, runs: visible, entries: [...next.values()] });
    if (content !== this.previous) {
      const temporary = `${this.path}.${process.pid}.tmp`;
      try {
        writeFileSync(temporary, content);
        renameSync(temporary, this.path);
        this.previous = content;
      } catch {
        // Cache writes are optional. Never fail startup or remove saved runs.
        try { rmSync(temporary, { force: true }); } catch {}
      }
    }
    return visible;
  }
}
