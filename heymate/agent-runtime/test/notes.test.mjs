import test from 'node:test';
import assert from 'node:assert/strict';
import { noteEdits, noteInstructions, noteToolDefinitions } from '../src/notes.mjs';

const edit = (md, name, args) => noteEdits[name](md, args);
const start = '# Laptop for Sam\n\n## In short\n- [ ] Compare models {now}\n- [ ] Decide\n\n## Compare\n| Model | Price |\n| --- | --- |\n| Air | $999 |\n';

test('a note fills in through the small edits', () => {
  let md = edit('', 'note_write', { markdown: start }).md;
  const steps = [
    ['note_insert', { below: '## Compare', markdown: '| Pro | $1,599 |' }],
    ['note_insert', { below: 'Budget', markdown: '- Under $1,200' }],
    ['note_reject', { line: 'pro', reason: 'Over budget' }],
    ['note_check', { step: 'compare the models', then: 'Decide' }],
    ['note_headline', { result: 'Get the Air', figure: '$999', remark: 'Fits the budget' }],
    ['note_change', { old: '$999 |', new: '$949 |' }],
  ];
  const notes = [];
  for (const [name, args] of steps) {
    const result = edit(md, name, args);
    assert.equal(result.error, undefined, name);
    if (result.note) notes.push(result.note);
    md = result.md;
  }
  assert.deepEqual(notes, ['made a new page "Budget"']);
  assert.equal(md, '# Laptop for Sam\n\n## In short\n\n> Get the Air {big="$999" note="Fits the budget"}\n\n'
    + '- [x] Compare models\n- [ ] Decide {now}\n\n## Compare\n| Model | Price |\n| --- | --- |\n| Air | $949 |\n'
    + '| Pro | $1,599 {out} |\n\n## Budget\n\n- Under $1,200\n');
});

test('edits find the line that was meant, and explain when nothing matches', () => {
  const md = '# Trip\n\n## Hotels\n- **Hotel Alpha** by the river\n  quiet rooms\n- Hotel Beta\n';
  assert.equal(edit(md, 'note_reject', { line: 'hotel alpha by the river', reason: 'Sold out' }).md,
    '# Trip\n\n## Hotels\n- **Hotel Alpha** by the river {out}\n  Sold out\n- Hotel Beta\n');
  assert.equal(edit(md, 'note_delete', { line: '- Hotel Beta' }).md, '# Trip\n\n## Hotels\n- **Hotel Alpha** by the river\n  quiet rooms\n');
  assert.equal(edit(md, 'note_delete', { line: 'Hotel Alpha' }).md, '# Trip\n\n## Hotels\n- Hotel Beta\n');
  assert.ok(edit(md, 'note_insert', { below: 'Hotel Beta', markdown: '- Hotel Gamma' }).md.endsWith('- Hotel Beta\n- Hotel Gamma\n'));
  const lost = edit(md, 'note_insert', { below: 'a sentence that is nowhere in it', markdown: 'x' });
  assert.equal(lost.md, md);
  assert.match(lost.error, /No line in the note matches .* Pages: # Trip · ## Hotels/);
  assert.match(edit(md, 'note_check', { step: 'Book' }).error, /No plan step matches "Book". Steps: \(none\)/);
});

test('a plan step that is rejected is removed rather than struck through', () => {
  const md = '# T\n\n## Plan\n- [ ] Call the hotel\n- [ ] Pack\n';
  assert.equal(edit(md, 'note_reject', { line: 'Call the hotel', reason: 'Not needed' }).md, '# T\n\n## Plan\n- [ ] Pack\n');
});

test('rows sent to a page grow its table, and a header row starts a new table', () => {
  const md = '## Compare\n| A | B |\n| --- | --- |\n| 1 | 2 |\n\nAfter the table.\n';
  assert.equal(edit(md, 'note_insert', { below: '## Compare', markdown: '| 3 | 4 |' }).md,
    '## Compare\n| A | B |\n| --- | --- |\n| 1 | 2 |\n| 3 | 4 |\n\nAfter the table.\n');
  assert.equal(edit(md, 'note_insert', { below: '## Compare', markdown: '| C | D |\n| - | - |' }).md,
    '## Compare\n| A | B |\n| --- | --- |\n| 1 | 2 |\n\nAfter the table.\n\n| C | D |\n| - | - |\n');
  assert.equal(edit(md, 'note_insert', { below: '| A | B |', markdown: 'Under the whole table' }).md,
    '## Compare\n| A | B |\n| --- | --- |\n| 1 | 2 |\n\nUnder the whole table\n\nAfter the table.\n');
});

test('changed text lands exactly as typed, even with $ patterns', () => {
  assert.equal(edit('Price: $10\n', 'note_change', { old: '$10', new: '$$10 or $& off' }).md, 'Price: $$10 or $& off\n');
});

test('code blocks keep their lines and their headings are not pages', () => {
  assert.equal(edit('', 'note_write', { markdown: '# T\n\n```py\na = 1\n\n\nb = 2\n```\n\n\n\nend' }).md, '# T\n\n```py\na = 1\n\n\nb = 2\n```\n\nend\n');
  const setup = '# Repo\n\n## Setup\n```bash\n# install deps\nnpm ci\n```\n\n## Next\n- ship\n';
  assert.equal(edit(setup, 'note_insert', { below: '## Setup', markdown: 'Then run the tests.' }).md,
    '# Repo\n\n## Setup\n```bash\n# install deps\nnpm ci\n```\n\nThen run the tests.\n\n## Next\n- ship\n');
  assert.equal(edit('# Repo\n\n```md\n## not a page\n```\n', 'note_headline', { result: 'Done' }).md,
    '# Repo\n\n## In short\n\n> Done\n\n```md\n## not a page\n```\n');
});

test('the headline card replaces the previous one and keeps its attributes well formed', () => {
  const md = '# T\n\n## In short\n> Old answer\n- [ ] Step\n';
  assert.equal(edit(md, 'note_headline', { result: 'New\nanswer', figure: 'say "hi" {x}', remark: 'aside' }).md,
    '# T\n\n## In short\n> New answer {big="say \'hi\' x" note="aside"}\n- [ ] Step\n');
  assert.equal(edit(md, 'note_headline', { result: ' ' }).error, 'result is empty');
});

test('any argument type and every half-streamed prefix gives a result, never an exception', () => {
  const md = '# T\n\n## P\n- [ ] 3\n| 10 | 4 |\n';
  assert.equal(edit(md, 'note_change', { old: 10, new: 12 }).md, '# T\n\n## P\n- [ ] 3\n| 12 | 4 |\n');
  assert.equal(edit(md, 'note_check', { step: 3 }).md, '# T\n\n## P\n- [x] 3\n| 10 | 4 |\n');
  const odd = [['note_insert', { below: 5, markdown: 7 }], ['note_delete', { line: 4 }], ['note_reject', {}], ['note_write', { markdown: 9 }],
    ['note_headline', {}], ['note_insert', undefined], ['note_check', null]];
  for (const [name, args] of odd) assert.equal(typeof edit(md, name, args ?? undefined).md, 'string', name);
  const call = { below: '## Compare', markdown: '| Pro | $1,599 |\n| Max | $2,499 |' };
  for (let i = 0; i <= call.markdown.length; i++) {
    const result = edit(start, 'note_insert', { ...call, markdown: call.markdown.slice(0, i) });
    assert.equal(typeof result.md, 'string');
    assert.ok(result.md.startsWith('# Laptop for Sam\n'));
  }
});

test('an argument leaked into `below` as raw markup is read as the markdown', () => {
  assert.equal(edit('# T\n\n## P\ntext\n', 'note_insert', { below: '## P <parameter name="markdown">more', markdown: '' }).md, '# T\n\n## P\ntext\n\nmore\n');
});

test('tool names and arguments are stable, and the instructions cover every edit', () => {
  assert.deepEqual(noteToolDefinitions.map(tool => [tool.name, Object.keys(tool.parameters.properties), tool.parameters.required]), [
    ['note_write', ['markdown'], ['markdown']],
    ['note_insert', ['below', 'markdown'], ['below', 'markdown']],
    ['note_change', ['old', 'new'], ['old', 'new']],
    ['note_delete', ['line'], ['line']],
    ['note_reject', ['line', 'reason'], ['line', 'reason']],
    ['note_check', ['step', 'then'], ['step']],
    ['note_headline', ['result', 'figure', 'remark'], ['result']],
  ]);
  for (const tool of noteToolDefinitions) {
    assert.equal(tool.parameters.additionalProperties, false);
    assert.ok(tool.description.length > 20);
    if (tool.name !== 'note_write') assert.ok(noteInstructions.includes(`${tool.name}(`), tool.name);
  }
  assert.equal(Object.keys(noteEdits).sort().join(), noteToolDefinitions.map(tool => tool.name).sort().join());
});
