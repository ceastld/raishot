import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import test from 'node:test';

// 只在内存里配置待测入口。选区、文件、进程、确认窗口和剪贴板均由下方替身提供。
const source = readFileSync(new URL('../examples/ocr-text/main.mjs', import.meta.url), 'utf8');
const setting = /^const CLI = '';$/gm;
assert.equal(source.match(setting)?.length, 1);
async function load(cli) {
  const code = cli ? source.replace(setting, () => 'const CLI = ' + JSON.stringify(cli) + ';') : source;
  const {main} = await import('data:text/javascript;base64,' + Buffer.from(code).toString('base64'));
  return main;
}

const cli = 'D:\\PRIVATE 工具\\raishot-cli.exe';
const main = await load(cli);
const original = await load();
const dir = 'C:\\PRIVATE 图片';
const image = dir + '\\票据 & 订单 ① %!.png';
const selection = {currentDirectory: dir, selectedPaths: [image]};
const text = '  PRIVATE 正文🧪\r\n\n A\tB "text":"原文" \\  \n';
const ocr = {kind: 'ocr', provider: 'windows', text};
const reply = {code: 0, stdout: JSON.stringify(ocr) + '\r\n', stderr: ''};
const copy = {status: 'selected', id: 'copy'};
const written = {written: true, sequenceNumber: 4294967295, writeId: '1234567890abcdef'.repeat(2)};
const failure = new Error('PRIVATE 原始错误');

function value(x) {
  if (x instanceof Error) throw x;
  return x;
}

function attempt({
  entry = main, input = {}, first = selection, second = first, stat = () => 'file',
  process = reply, choice = copy, receipt = written, notify,
} = {}) {
  const calls = [];
  function record(name, args) {
    calls.push({name, args});
  }
  const get = name => calls.filter(c => c.name === name).map(c => c.args);
  let reads = 0;
  const result = entry({
    apiVersion: 1, input,
    desktop: {explorerContext(...args) {
      record('selection', args);
      return value(++reads === 1 ? first : second);
    }},
    fs: {stat(...args) {
      record('stat', args);
      return {kind: value(stat(args[0], reads))};
    }},
    process: {capture(...args) {
      record('capture', args);
      return value(process);
    }},
    ui: {
      choose(...args) { record('choice', args); return value(choice); },
      notify(...args) { record('notice', args); return value(notify); },
    },
    clipboard: {writeText(...args) {
      record('write', args);
      return value(receipt);
    }},
  });
  assert.equal(typeof result?.ok, 'boolean', '动作应同步返回结果');
  assert.doesNotMatch(JSON.stringify([result, get('notice'), get('choice')]), /PRIVATE|票据|原始错误|[a-z]:\\\\/i);
  return {result, get, order: calls.map(c => c.name)};
}

function stopped(options, captures, choices, writes = 0) {
  const run = attempt(options);
  assert.equal(run.result.ok, false);
  assert.equal(run.get('capture').length, captures);
  assert.equal(run.get('choice').length, choices);
  assert.equal(run.get('write').length, writes);
  return run;
}

test('默认禁用，绑定参数不能启用、替换程序、指定图片或跳过确认', async () => {
  const disabled = stopped({entry: original}, 0, 0);
  assert.equal(disabled.result.state, 'disabled');
  assert.equal(disabled.get('selection').length + disabled.get('stat').length, 0);
  for (const input of [null, [], 'PRIVATE', {cli}, {path: image}, {copy: true}, {enabled: true}]) {
    const run = stopped({input}, 0, 0);
    assert.equal(run.get('selection').length + run.get('stat').length, 0);
  }
  for (const path of ['raishot-cli.exe', 'D:\\PRIVATE\\other.exe', '\\\\server\\PRIVATE\\raishot-cli.exe']) {
    stopped({entry: await load(path)}, 0, 0);
  }
});

test('单张静态图使用独立参数，明确确认后复核选区并逐字复制一次', () => {
  for (const extension of ['PNG', 'jpg', 'JpEg', 'bmp', 'webp']) {
    const path = image.slice(0, -3) + extension;
    const {result, get, order} = attempt({first: {currentDirectory: dir, selectedPaths: [path]}});
    assert.equal(result.ok, true);
    assert.equal(result.state, 'copied');
    assert.deepEqual(get('capture'), [[cli, ['--ocr-file', path, '--ocr-provider', 'windows', '--ocr-text-json'],
      {timeoutMs: 20000, allowNonZero: true}]]);
    assert.equal(get('choice').length, 1);
    const {items} = get('choice')[0][0];
    assert.deepEqual(items.map(i => i.id), ['cancel', 'copy']);
    assert.deepEqual(get('selection'), [[], []]);
    assert.deepEqual(get('write'), [[text, {excludeFromHistory: true}]]);
    assert.ok(get('notice').length > 0);
    const before = order.indexOf('capture'), confirm = order.indexOf('choice');
    const recheck = order.lastIndexOf('selection'), write = order.indexOf('write');
    assert.ok(order.indexOf('selection') < before && before < confirm && confirm < recheck && recheck < write);
    const files = get('stat').map(([file]) => file);
    assert.ok(files.includes(cli) && files.filter(f => f === path).length >= 2);
    assert.ok(order.lastIndexOf('stat') > confirm && order.lastIndexOf('stat') < write);
  }
});

test('非单选、本机以外的路径、危险文件名或文件不可用时不识别', () => {
  for (const selectedPaths of [
    [], [image, image], ['PRIVATE.png'], ['\\\\server\\PRIVATE.png'], ['C:\\OneDrive\\PRIVATE.png'],
    ['C:\\PRIVATE\\..\\a.png'], ['C:\\PRIVATE:stream.png'], ['C:\\PRIVATE\\NUL.png'],
    ['C:\\PRIVATE\\a\u202e.png'], ['C:\\PRIVATE\\bad\nname.png'], ['C:\\PRIVATE\\a.gif'], [null],
  ]) stopped({first: {currentDirectory: dir, selectedPaths}}, 0, 0);
  stopped({first: failure}, 0, 0);
  for (const target of [cli, image]) {
    for (const kind of ['missing', 'directory', 'other', failure]) {
      stopped({stat: path => path === target ? kind : 'file'}, 0, 0);
    }
  }
});

test('命令失败、伪造或重复的字段以及无效正文都不能进入确认窗口', () => {
  const bad = [
    '', 'null', '[]', JSON.stringify([ocr]), reply.stdout + '{}',
    ...['', ' \t\r\n', 'PRIVATE\0', '\ud800', '\udfff', null, 1, ['PRIVATE']].map(t => JSON.stringify({...ocr, text: t})),
    JSON.stringify({...ocr, kind: 'table'}), JSON.stringify({...ocr, provider: 'ppocr'}),
    JSON.stringify({...ocr, extra: 'PRIVATE'}), JSON.stringify({kind: 'ocr', provider: 'windows'}),
    '{"kind":"ocr","provider":"windows","text":"first","text":"PRIVATE"}',
    '{"kind":"ocr","provider":"windows","te\\u0078t":"first","text":"PRIVATE"}',
    '{"kind":"ocr","provider":"other","provider":"windows","text":"PRIVATE"}',
    '{"kind":"ocr","provider":"windows","__proto__":{},"text":"PRIVATE"}',
  ];
  for (const stdout of bad) stopped({process: {...reply, stdout}}, 1, 0);
  for (const process of [failure, null, {...reply, code: 1, stderr: 'PRIVATE'}, {...reply, code: '0'},
    {...reply, stdout: reply.stdout + ' '.repeat(65536)}, {...reply, stderr: 'x'.repeat(65536)}]) {
    stopped({process}, 1, 0);
  }
});

test('紧凑输出恰好达到脚本上限时仍完整复制，超过即在确认前停止', () => {
  const overhead = JSON.stringify({...ocr, text: ''}).length + 1;
  for (const unit of ['x', '\\', '"', '🧪']) {
    const size = JSON.stringify(unit).length - 2;
    const length = 32768 - overhead;
    const content = unit.repeat(Math.floor(length / size)) + 'x'.repeat(length % size);
    const stdout = JSON.stringify({...ocr, text: content}) + '\n';
    assert.equal(stdout.length, 32768);
    const run = attempt({process: {...reply, stdout}});
    assert.equal(run.result.state, 'copied');
    assert.deepEqual(run.get('write'), [[content, {excludeFromHistory:true}]]);
    const over = stopped({process: {...reply, stdout, stderr: '!'}}, 1, 0);
    assert.equal(over.result.state, 'too_long');
  }
});

test('取消、超时和无效选择不复制，确认后原窗口、选区或文件失效也停止', () => {
  const cancel = stopped({choice: {status: 'selected', id: 'cancel'}}, 1, 1);
  assert.equal(cancel.result.state, 'cancelled');
  for (const choice of [null, failure, {id: 'copy'}, {status: 'cancelled', reason: 'timeout', id: 'copy'},
    {...copy, reason: 'timeout'}, {status: 'selected', id: 'other'}]) stopped({choice}, 1, 1);
  for (const second of [failure, null, {...selection, currentDirectory: 'C:\\PRIVATE2'},
    {...selection, selectedPaths: [dir + '\\替换.png']}, {...selection, selectedPaths: []}]) {
    assert.equal(stopped({second}, 1, 1).get('selection').length, 2);
  }
  for (const kind of ['missing', 'directory', failure]) {
    stopped({stat: (path, reads) => path === image && reads > 1 ? kind : 'file'}, 1, 1);
  }
});

test('写入后仅接受完整的确认回执，超时和错配均不重试', () => {
  for (const receipt of [
    null, failure, {}, {written: true}, {...written, written: false}, {...written, written: 1},
    {...written, error: 'PRIVATE'},
    ...[-1, 1.5, 4294967296, '1', true].map(sequenceNumber => ({...written, sequenceNumber})),
    ...['', 'a'.repeat(31), 'A'.repeat(32), 'x'.repeat(32), null].map(writeId => ({...written, writeId})),
  ]) {
    const run = stopped({receipt}, 1, 1, 1);
    assert.equal(run.result.state, 'write_unconfirmed');
  }
  const success = attempt({notify: failure, receipt: {...written, sequenceNumber: 0}});
  assert.equal(success.result.state, 'copied');
  assert.equal(success.get('write').length, 1);
});
