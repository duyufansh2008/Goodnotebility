import type {DocumentItem} from '../documents/documents';
import type {Item, Stroke} from '../ink/ink';

type Change = {before: Item[]; after: Item[]};

// Items are the original scene objects. Keep stacks outside Svelte's deep proxies.
export class BoardHistory {
  private past: Change[] = [];
  private future: Change[] = [];

  constructor(private counts: (undo: number, redo: number) => void) {}

  private publish() {
    this.counts(this.past.length, this.future.length);
  }

  reopen(items: Item[]) {
    this.past = items.map(item => ({before: [], after: [item]}));
    this.future = [];
    this.publish();
  }

  record(before: Item[], after: Item[]) {
    this.past.push({before, after});
    this.future = [];
    this.publish();
  }

  // A just-drawn invocation mark and its removal cancel each other out.
  consumeMark(mark: Stroke) {
    const last = this.past.at(-1);
    if (last && !last.before.length && last.after.length === 1 && last.after[0].id === mark.id) {
      this.past.pop();
      this.future = [];
      this.publish();
    } else {
      this.record([mark], []);
    }
  }

  undo() {
    const change = this.past.pop();
    if (change) this.future.push(change);
    this.publish();
    return change;
  }

  redo() {
    const change = this.future.pop();
    if (change) this.past.push(change);
    this.publish();
    return change;
  }

  rename(doc: DocumentItem) {
    for (const change of [...this.past, ...this.future]) {
      for (const list of [change.before, change.after]) {
        for (const [i, item] of list.entries()) {
          if (item.tool === 'document' && item.id === doc.id) list[i] = {...item, name: doc.name};
        }
      }
    }
  }

  // A remote edit invalidates an entire local operation, including multi-item moves.
  discardConflicts(ids: Set<string>) {
    if (!ids.size) return;
    const changed = (item: Item) => ids.has(item.id);
    const keep = (change: Change) => !change.before.some(changed) && !change.after.some(changed);
    this.past = this.past.filter(keep);
    this.future = this.future.filter(keep);
    this.publish();
  }
}
