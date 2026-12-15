// The chat note: one markdown page per chat in HeyMate's Notes folder, rendered by NoteMarkdownView.
//
// Format the app understands:
//   # Title              the note's name
//   ## Page              a section; the first one holds the headline card
//   - [ ] step {now}     plan steps; {now} marks the step being worked on
//   - option {out}       a ruled-out option, shown struck through ({out} also works at the end of a table row)
//   > result {big="…" note="…"}   the headline card: a one-line result, a short figure and a remark
//
// The model refers to lines loosely, so every edit locates its target by meaning when the exact text is missing.
// The live preview applies edits to half-streamed arguments: every argument is coerced to text, and a bad call
// returns { error } instead of throwing.

const str = value => (value === undefined || value === null ? '' : String(value));

// ---------------------------------------------------------------------------------------------- line classification

const LIST_ITEM = /^(?:[-*+•]|\d+[.)])\s/;
const STEP = /^\s*[-*]\s+\[([ xX])\]/;
const HEADING = /^(#{1,6})\s/;
const STATUS_MARK = /\s*\{(?:now|out)\}\s*$/i;

function classify(line) {
  const raw = str(line);
  const trimmed = raw.trim();
  if (trimmed === '') return 'blank';
  if (trimmed.startsWith('```')) return 'fence';
  if (trimmed === ':::') return 'close';
  if (trimmed.startsWith(':::')) return 'open';
  if (trimmed.startsWith('::')) return 'object';
  if (HEADING.test(trimmed)) return 'heading';
  if (trimmed.startsWith('|')) return 'row';
  if (trimmed.startsWith('>')) return 'quote';
  const indented = raw !== raw.trimStart();
  if (indented) return 'detail';
  return LIST_ITEM.test(trimmed) ? 'item' : 'text';
}

// For each line: is it code (inside a fence), and is it inside a fence or a ::: container? Headings in code are
// not pages.
function regions(lines) {
  const code = new Array(lines.length).fill(false);
  const inside = new Array(lines.length + 1).fill(false); // inside[p]: the gap before line p is within a block
  let fence = false;
  let container = false;
  lines.forEach((line, index) => {
    code[index] = fence;
    const kind = classify(line);
    if (kind === 'fence') fence = !fence;
    else if (!fence && kind === 'open') container = true;
    else if (!fence && kind === 'close') container = false;
    inside[index + 1] = fence || container;
  });
  const depth = index => {
    if (code[index]) return 0;
    const found = HEADING.exec(str(lines[index]).trim());
    return found ? found[1].length : 0;
  };
  return { depth, inside };
}

// -------------------------------------------------------------------------------------------------- normalising

// Unix newlines, no blank line at the start, at most one blank line in a row outside code, one newline at the end.
function normalize(markdown) {
  const out = [];
  let fence = false;
  for (const line of str(markdown).replace(/\r\n?/g, '\n').split('\n')) {
    const blank = line.trim() === '' && !fence;
    if (blank && (out.length === 0 || out[out.length - 1] === '')) continue;
    if (line.trim().startsWith('```')) fence = !fence;
    out.push(blank ? '' : line);
  }
  while (out.length && out[out.length - 1] === '') out.pop();
  return out.length ? out.join('\n') + '\n' : '';
}
const toLines = markdown => {
  const text = normalize(markdown);
  return text ? text.slice(0, -1).split('\n') : [];
};
const fromLines = lines => normalize(lines.join('\n'));

// --------------------------------------------------------------------------------------------- finding a line

// What a line says, without markdown syntax, status marks or case.
function plain(line) {
  let s = str(line).trim();
  s = s.replace(/(\s*\{[^{}]*\})+$/, '');
  s = s.replace(/^#+\s*/, '').replace(/^>\s*/, '');
  s = s.replace(/^[-*+•]\s+\[[ xX]\]\s*/, '').replace(/^(?:[-*+•]|\d+[.)])\s*/, '');
  s = s.replace(/^::+[A-Za-z]+\[?/, '').replace(/\]$/, '');
  s = s.replace(/[*_`~]{2}|`/g, '');
  return s.replace(/\s+/g, ' ').trim().toLowerCase();
}
function tokens(line) {
  const set = new Set();
  for (const word of plain(line).split(/[^\p{L}\p{N}$%.£€]+/u)) if (word.length >= 2) set.add(word);
  return set;
}

// Index of the line the caller meant, or -1. Tries an exact match, then the same words, then containment, and
// finally the line sharing the most words (Dice similarity of at least one half).
function locate(lines, query, accept = () => true) {
  const wanted = str(query).split('\n').map(part => part.trim()).filter(Boolean)[0] || '';
  if (!wanted) return -1;
  const candidates = [];
  lines.forEach((line, index) => { if (line.trim() && accept(line, index)) candidates.push(index); });
  const target = plain(wanted);
  const tests = [
    index => lines[index].trim() === wanted,
    index => target !== '' && plain(lines[index]) === target,
    index => lines[index].includes(wanted),
    index => target.length >= 4 && plain(lines[index]).includes(target),
  ];
  for (const test of tests) {
    const hit = candidates.find(test);
    if (hit !== undefined) return hit;
  }
  const want = tokens(wanted);
  if (want.size === 0) return -1;
  let bestIndex = -1;
  let bestScore = 0;
  for (const index of candidates) {
    const have = tokens(lines[index]);
    if (have.size === 0) continue;
    let common = 0;
    want.forEach(word => { if (have.has(word)) common += 1; });
    const score = (2 * common) / (want.size + have.size);
    if (score > bestScore) { bestScore = score; bestIndex = index; }
  }
  return bestScore >= 0.5 ? bestIndex : -1;
}

// ------------------------------------------------------------------------------------------------ block extents

// The first line after the block that starts at `start`. A heading's block is its page: up to the next heading of
// the same or a higher level (a # title stops at the first ## page), without trailing blank lines. A list item
// carries its indented details; fences and containers run to their closing line; a table row carries the rest of
// its table unless rows are being added right below it.
function blockStop(lines, start, insertingRows) {
  const { depth } = regions(lines);
  const level = depth(start);
  if (level > 0) {
    const limit = Math.max(level, 2);
    let stop = start + 1;
    while (stop < lines.length) {
      const next = depth(stop);
      if (next > 0 && next <= limit) break;
      stop += 1;
    }
    while (stop > start + 1 && lines[stop - 1].trim() === '') stop -= 1;
    return stop;
  }
  const kind = classify(lines[start]);
  const scan = (from, keepGoing) => {
    let index = from;
    while (index < lines.length && keepGoing(classify(lines[index]))) index += 1;
    return index;
  };
  if (kind === 'fence') return Math.min(scan(start + 1, k => k !== 'fence') + 1, lines.length);
  if (kind === 'open') return Math.min(scan(start + 1, k => k !== 'close') + 1, lines.length);
  if (kind === 'item') return scan(start + 1, k => k === 'detail');
  if (kind === 'row' && !insertingRows) return scan(start + 1, k => k === 'row');
  return start + 1;
}

// ---------------------------------------------------------------------------------------------------- inserting

// Neighbouring lines that belong together and take no blank line between them.
function joined(upper, lower) {
  const a = classify(upper);
  const b = classify(lower);
  const listy = k => k === 'item' || k === 'detail';
  if (listy(a) && listy(b)) return true;
  return a === b && (a === 'row' || a === 'quote');
}
function needsGap(upper, lower, within) {
  if (within || upper === undefined || lower === undefined) return false;
  if (upper.trim() === '' || lower.trim() === '') return false;
  return !joined(upper, lower);
}
function insertLines(lines, position, newLines) {
  const body = newLines.slice();
  while (body.length && body[0].trim() === '') body.shift();
  while (body.length && body[body.length - 1].trim() === '') body.pop();
  if (body.length === 0) return lines;
  const within = position > 0 && position < lines.length && regions(lines).inside[position];
  const before = lines.slice(0, position);
  const after = lines.slice(position);
  const result = before.slice();
  if (needsGap(before[before.length - 1], body[0], within)) result.push('');
  result.push(...body);
  if (needsGap(body[body.length - 1], after[0], within)) result.push('');
  result.push(...after);
  return result;
}

function pageList(lines) {
  const { depth } = regions(lines);
  const names = lines.filter((_, index) => depth(index) > 0);
  return names.length ? names.join(' · ') : '(none)';
}
function missing(markdown, query, hint = '') {
  return { md: markdown, error: `No line in the note matches "${str(query).slice(0, 80)}".${hint}` };
}
const isSeparatorRow = line => /^\s*\|[\s|:-]*-[\s|:-]*\|?\s*$/.test(line);

// ------------------------------------------------------------------------------------------------------- edits

function insert(markdown, args = {}) {
  let below = str(args.below);
  let text = str(args.markdown);
  // Some models stream the next argument into this one as raw markup: <parameter name="markdown">…
  const leak = /<parameter name="\w+">/.exec(below);
  if (leak) {
    if (!text) text = below.slice(leak.index + leak[0].length);
    below = below.slice(0, leak.index).trim();
  }
  // A multi-line `below` with no markdown is the content itself.
  if (!text && below.includes('\n')) { text = below; below = ''; }
  const lines = toLines(markdown);
  const adding = text.replace(/\r\n?/g, '\n').split('\n');
  if (!below.trim()) return { md: fromLines(insertLines(lines, lines.length, adding)) };

  const { depth } = regions(lines);
  const wantsPage = HEADING.test(below.trim());
  const at = locate(lines, below, wantsPage ? (_, index) => depth(index) > 0 : undefined);
  if (at < 0) {
    const name = below.replace(/^#+\s*/, '').trim();
    const looksLikePage = /^##\s/.test(below.trim()) || (name !== '' && name.split(/\s+/).length <= 5 && !/[|:>]/.test(name));
    if (!looksLikePage) return missing(markdown, below, ` Pages: ${pageList(lines)}`);
    const withPage = insertLines(lines, lines.length, [`## ${name}`]);
    return { md: fromLines(insertLines(withPage, withPage.length, adding)), note: `made a new page "${name}"` };
  }

  const content = adding.filter(line => line.trim() !== '');
  const onlyRows = content.length > 0 && content.every(line => classify(line) === 'row') && !content.some(isSeparatorRow);
  const stop = blockStop(lines, at, onlyRows);
  // Rows aimed at a page grow the page's last table instead of starting a new one.
  if (depth(at) > 0 && onlyRows) {
    let lastRow = -1;
    for (let index = at + 1; index < stop; index += 1) if (classify(lines[index]) === 'row') lastRow = index;
    if (lastRow >= 0) return { md: fromLines([...lines.slice(0, lastRow + 1), ...content, ...lines.slice(lastRow + 1)]) };
  }
  return { md: fromLines(insertLines(lines, stop, adding)) };
}

function change(markdown, args = {}) {
  const old = str(args.old);
  const replacement = str(args.new);
  if (!old) return { md: markdown, error: 'old is empty' };
  const text = normalize(markdown);
  const spot = text.indexOf(old);
  // Joined by hand: String.prototype.replace would treat "$&" or "$$" in a price as a pattern.
  if (spot >= 0) return { md: normalize(text.slice(0, spot) + replacement + text.slice(spot + old.length)) };
  const lines = toLines(markdown);
  const at = locate(lines, old);
  if (at < 0) return missing(markdown, old);
  const swapped = replacement ? replacement.split('\n') : [];
  return { md: fromLines([...lines.slice(0, at), ...swapped, ...lines.slice(at + 1)]) };
}

function withStatus(line, status) {
  const clean = line.replace(STATUS_MARK, '');
  if (classify(line) !== 'row') return `${clean} {${status}}`;
  return `${clean.replace(/\s*\|\s*$/, '').replace(STATUS_MARK, '')} {${status}} |`;
}

function remove(markdown, args = {}) {
  const lines = toLines(markdown);
  const at = locate(lines, args.line);
  if (at < 0) return missing(markdown, args.line);
  let stop = at + 1;
  const kind = classify(lines[at]);
  if (kind === 'item') while (stop < lines.length && classify(lines[stop]) === 'detail') stop += 1;
  if (kind === 'open') {
    while (stop < lines.length && classify(lines[stop]) !== 'close') stop += 1;
    stop = Math.min(stop + 1, lines.length);
  }
  return { md: fromLines([...lines.slice(0, at), ...lines.slice(stop)]) };
}

// A rejected option stays visible, struck through; a list item's details are replaced by the reason.
function reject(markdown, args = {}) {
  const reason = str(args.reason).replace(/\s*\n\s*/g, ' ').trim();
  const lines = toLines(markdown);
  const at = locate(lines, args.line);
  if (at < 0) return missing(markdown, args.line);
  const kind = classify(lines[at]);
  if ((kind !== 'item' && kind !== 'row') || STEP.test(lines[at])) return remove(markdown, { line: args.line });
  let stop = at + 1;
  if (kind === 'item') while (stop < lines.length && classify(lines[stop]) === 'detail') stop += 1;
  const why = kind === 'item' && reason ? [`  ${reason}`] : [];
  return { md: fromLines([...lines.slice(0, at), withStatus(lines[at], 'out'), ...why, ...lines.slice(stop)]) };
}

function check(markdown, args = {}) {
  const lines = toLines(markdown);
  const isOpen = line => STEP.exec(line)?.[1] === ' ';
  let at = locate(lines, args.step, isOpen);
  if (at < 0) at = locate(lines, args.step, line => STEP.test(line));
  if (at < 0) {
    const steps = lines.filter(line => STEP.test(line)).map(plain);
    return { md: markdown, error: `No plan step matches "${str(args.step).slice(0, 60)}". Steps: ${steps.length ? steps.join(' · ') : '(none)'}` };
  }
  const updated = lines.map(line => (STEP.test(line) ? line.replace(/\s*\{now\}\s*$/i, '') : line));
  updated[at] = updated[at].replace('[ ]', '[x]');
  if (str(args.then)) {
    const current = locate(updated, args.then, isOpen);
    if (current >= 0) updated[current] = `${updated[current]} {now}`;
  }
  return { md: fromLines(updated) };
}

const cardValue = value => str(value).replace(/"/g, "'").replace(/[{}]/g, '').trim();

function headline(markdown, args = {}) {
  const result = str(args.result).replace(/\n/g, ' ').trim();
  if (!result) return { md: markdown, error: 'result is empty' };
  const attributes = [];
  if (args.figure) attributes.push(`big="${cardValue(args.figure)}"`);
  if (args.remark) attributes.push(`note="${cardValue(args.remark)}"`);
  const card = attributes.length ? `> ${result} {${attributes.join(' ')}}` : `> ${result}`;

  let lines = toLines(markdown);
  const firstPage = () => {
    const { depth } = regions(lines);
    return lines.findIndex((_, index) => depth(index) === 2);
  };
  if (firstPage() < 0) {
    const { depth } = regions(lines);
    const title = lines.findIndex((_, index) => depth(index) === 1);
    lines = insertLines(lines, title + 1, ['## In short']);
  }
  const page = firstPage();
  const { depth } = regions(lines);
  let stop = page + 1;
  while (stop < lines.length && depth(stop) !== 1 && depth(stop) !== 2) stop += 1;
  for (let index = page + 1; index < stop; index += 1) {
    if (classify(lines[index]) === 'quote') {
      const next = lines.slice();
      next[index] = card;
      return { md: fromLines(next) };
    }
  }
  return { md: fromLines(insertLines(lines, page + 1, [card])) };
}

function replaceAll(markdown, args = {}) {
  const text = str(args.markdown);
  if (!text) return { md: markdown, error: 'markdown is empty' };
  return { md: fromLines(toLines(text)) };
}

// Each edit takes the current markdown and the call's arguments and returns { md } (optionally with a `note` for the
// model), or { md: unchanged, error } which goes back to the model as the tool result.
export const noteEdits = {
  note_write: replaceAll,
  note_insert: insert,
  note_change: change,
  note_delete: remove,
  note_reject: reject,
  note_check: check,
  note_headline: headline,
};

const objectSchema = (properties, required) => ({ type: 'object', properties, required, additionalProperties: false });
const text = description => ({ type: 'string', description });

export const noteToolDefinitions = [
  { name: 'note_write',
    description: 'Write the whole note, replacing what is there. Use it to start a note or when the task changes completely; '
      + 'otherwise use the smaller note edits so finished lines stay put while the user watches.',
    parameters: objectSchema({ markdown: text('the complete note: # title, ## pages, plan steps, tables, headline card') }, ['markdown']) },
  { name: 'note_insert',
    description: 'Add markdown to the note. `below` picks the spot: a ## page heading adds to the end of that page (creating it if '
      + 'needed), any line of the note puts the new text right under it (under a table row it becomes the next row), and "" adds to the end.',
    parameters: objectSchema({ below: text('a ## page heading, a line of the note, or "" for the end'), markdown: text('the markdown to add') }, ['below', 'markdown']) },
  { name: 'note_change',
    description: 'Change text already in the note: a number, a table cell or a whole line.',
    parameters: objectSchema({ old: text('the text as it is in the note now'), new: text('what it should say') }, ['old', 'new']) },
  { name: 'note_delete',
    description: 'Delete a line (and a list item\'s indented details) from the note.',
    parameters: objectSchema({ line: text('the line to delete, or enough of it to identify it') }, ['line']) },
  { name: 'note_reject',
    description: 'Mark an option as ruled out. The list item or table row stays visible, struck through, and a list item shows the reason under it.',
    parameters: objectSchema({ line: text('the option\'s line, or enough of it to identify it'), reason: text('why it was ruled out') }, ['line', 'reason']) },
  { name: 'note_check',
    description: 'Tick off a finished plan step, and optionally mark the step you are starting now.',
    parameters: objectSchema({ step: text('words from the finished step'), then: text('words from the step now in progress (optional)') }, ['step']) },
  { name: 'note_headline',
    description: 'Set the headline card at the top of the note (> result {big="…" note="…"}). Calling it again updates the card.',
    parameters: objectSchema({ result: text('the outcome in one short line'), figure: text('a key number or name, 12 characters at most (optional)'),
      remark: text('a small comment shown under the result (optional)') }, ['result']) },
];

export const noteInstructions = `Note edits:
- note_insert(below, markdown): below="## Costs" adds to the end of the Costs page (it is created if missing); below=<a line in the note> puts the markdown straight under that line, so under a table row it is the next row and under a list item the next item; below="" adds to the end of the note.
- note_change(old, new): fix one number, cell or line where it is.
- note_reject(line, reason): an option you ruled out stays on the page, struck through, with the reason. note_delete(line) removes a line completely.
- note_check(step, then): tick the finished step and mark the one you start next.
- note_headline(result, figure, remark): the card at the top of the note; figure is its big number or name, remark a short comment.
Keeping it tidy:
- Plan steps are only the steps. Put each finding where it will live in the finished note (comparisons under ## Compare, prices under ## Costs, links under ## Sources and so on), already in final form, never under a plan step.
- One table per comparison. Write its header row once and add rows to it (below = the page heading or its last row); a page with a table never gets a second one.
The edits return nothing you need to wait for, so carry on in the same turn. Change note.md only with these tools, never with write, edit, bash or apply_patch.`;
