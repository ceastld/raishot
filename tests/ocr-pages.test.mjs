import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import test from 'node:test';

// 路径、文件内容与所有宿主调用都是合成的。只在内存中替换本地程序和相对导入。
const read = name => readFileSync(new URL('../examples/ocr-text/' + name, import.meta.url), 'utf8');
const common = read('main.mjs');
const pages = read('pages.mjs');
const setting = /^const CLI = '';$/gm;
const dependency = /(['"])\.\/main\.mjs\1/g;
const asUrl = code => 'data:text/javascript;base64,' + Buffer.from(code).toString('base64');
assert.equal(common.match(setting)?.length, 1);
assert.equal(pages.match(dependency)?.length, 1);
async function load(program) {
  const code = program ? common.replace(setting, () => 'const CLI = ' + JSON.stringify(program) + ';') : common;
  const source = pages.replace(dependency, () => JSON.stringify(asUrl(code)));
  return (await import(asUrl(source))).main;
}

const cli = 'D:\\PRIVATE 工具\\raishot-cli.exe';
const main = await load(cli);
const dir = 'C:\\PRIVATE 图片';
const images = ['Z & 收据 %!.PNG', 'B②.JpEg', 'A.webp', 'D.bmp'].map(name => dir + '\\' + name);
const pair = images.slice(0, 2);
const selection = (paths, folder = dir) => ({currentDirectory:folder, selectedPaths:[...paths]});
const digests = ['ab', 'ce', '23', '45'].map(x => x.repeat(32));
const texts = [' PRIVATE 正文一 🧪\r\n', '第二页\n\n\tPRIVATE 总计  99 元  ', '第三页', '第四页'];
const failed = new Error('PRIVATE 原始错误');
const pick = id => ({status:'selected', id});
const receipt = {written:true, sequenceNumber:42, writeId:'ab'.repeat(16)};
const output = data => ({code:0, stdout:JSON.stringify(data) + '\r\n', stderr:''});
const hashes = sha256 => output({kind:'ocr_inputs', sha256});
const ocr = (text, input_sha256) => output({kind:'ocr', provider:'windows', text, input_sha256});
const expectedWrite = text => [[text, {excludeFromHistory:true}]];
const menuIds = run => run.get('choose')[0][0].items.map(item => item.id);

function attempt({
  entry = main, input = {}, paths = pair, readSelection = () => selection(paths),
  stat = () => 'file', hash = () => hashes(digests.slice(0, paths.length)),
  content = texts, recognize = i => ocr(content[i], digests[i]),
  choice = pick('copy-all'), write = receipt, notify,
} = {}) {
  const calls = [];
  const get = name => calls.filter(c => c.name === name).map(c => c.args);
  function record(name, args, reply) {
    calls.push({name, args:structuredClone(args)});
    if (reply instanceof Error) throw reply;
    return reply;
  }
  let scans = 0, checks = 0, pagesRead = 0;
  const result = entry({
    apiVersion:1, input,
    desktop:{explorerContext(...args) { return record('selection', args, readSelection(++scans)); }},
    fs:{stat(...args) { return {kind:record('stat', args, stat(args[0], scans))}; }},
    process:{capture(...args) {
      const flag = args[1]?.[0];
      if (flag === '--ocr-inputs-json') return record('hash', args, hash(++checks));
      return record('ocr', args, recognize(pagesRead++));
    }},
    ui:{
      choose(...args) { return record('choose', args, choice); },
      notify(...args) { return record('notify', args, notify); },
    },
    clipboard:{writeText(...args) { return record('write', args, write); }},
  });
  assert.equal(typeof result?.ok, 'boolean');
  assert.ok(calls.length + 3 <= 32, '给外层菜单预留 3 次宿主调用');
  assert.ok(scans <= 3 && checks <= 3 && pagesRead <= paths.length);
  for (const name of ['choose','notify','write']) assert.ok(get(name).length <= 1);
  for (const [program, args, options] of get('hash')) {
    assert.equal(program, cli);
    assert.deepEqual(args, ['--ocr-inputs-json', ...paths]);
    assert.deepEqual(options, {timeoutMs:3000, allowNonZero:true});
  }
  for (const [i, [program, args, options]] of get('ocr').entries()) {
    assert.equal(program, cli);
    assert.deepEqual(args, ['--ocr-file', paths[i], '--ocr-provider', 'windows', '--ocr-text-json',
      '--ocr-expected-sha256', digests[i]]);
    assert.deepEqual(options, {timeoutMs:Math.floor(20000 / paths.length), allowNonZero:true});
  }
  assert.doesNotMatch(JSON.stringify([result, get('notify')]), /PRIVATE|正文一|第二页|总计|原始错误|[a-z]:\\\\/i);
  return {result, get, order:calls.map(c => c.name)};
}

function stopped(options, menus = 0) {
  const run = attempt(options);
  assert.equal(run.result.ok, false);
  assert.equal(run.get('choose').length, menus);
  assert.deepEqual(run.get('write'), []);
  return run;
}

test('禁用或非法输入不能启动，拒绝多于四张、重复、非本机和不可用的文件', async () => {
  for (const options of [
    {entry:await load()}, {entry:await load('raishot-cli.exe')}, {input:{paths:pair}}, {input:{copy:true}},
    {readSelection:() => null}, {readSelection:() => failed}, {readSelection:() => ({})},
    ...[[], [...images,dir + '\\5.jpg'], [pair[0],pair[0]], [pair[0],pair[0].toLowerCase()],
      ...[null,'x.png','\\\\server\\x.png','C:\\OneDrive\\x.png',dir + '\\..\\x.png',dir + '\\NUL.png',
        dir + '\\x.gif',dir + '\\file:stream.png'].map(bad => [pair[0], bad])].map(paths => ({paths})),
    ...[cli,pair[1]].flatMap(target => ['directory','missing',failed].map(kind => ({
      stat:path => path === target ? kind : 'file',
    }))),
  ]) {
    const {get} = stopped(options);
    assert.equal(get('hash').length + get('ocr').length, 0);
  }
});

test('单张保持原文行号，菜单前和确认后重新校验选区与图片摘要', () => {
  const paths = [dir + '\\选图.jpg'];
  for (const [id,expected] of [['copy-all',texts[1]],['line-3',texts[1].split('\n')[2]]]) {
    const run = attempt({paths, content:[texts[1]], choice:pick(id)});
    assert.equal(run.result.ok, true);
    assert.deepEqual(menuIds(run), ['cancel','copy-all','line-1','line-3']);
    assert.deepEqual(run.get('write'), expectedWrite(expected));
    assert.deepEqual(run.order.filter(name => !['stat','notify'].includes(name)),
      ['selection','hash','ocr','selection','hash','choose','selection','hash','write']);
  }
});

test('按原选区顺序识别，整批、单页和单行都只复制未经裁剪的原文', () => {
  for (const [id,expected] of [
    ['copy-all',texts.join('\r\n\r\n')], ['page-1',texts[0]], ['page-2-line-3',texts[1].split('\n')[2]],
  ]) {
    const run = attempt({paths:images, choice:pick(id)});
    assert.equal(run.result.ok, true);
    assert.equal(run.result.state, 'copied');
    assert.equal(run.order.length, 26);
    assert.deepEqual(run.order.filter(name => !['stat','notify'].includes(name)),
      ['selection','hash','ocr','ocr','ocr','ocr','selection','hash','choose','selection','hash','write']);
    assert.deepEqual(menuIds(run).slice(0,2), ['cancel','copy-all']);
    assert.ok(menuIds(run).includes(id));
    const stats = run.get('stat').map(([path]) => path);
    assert.ok(stats.includes(cli));
    for (const path of images) assert.equal(stats.filter(item => item === path).length, 3);
    assert.deepEqual(run.get('write'), expectedWrite(expected));
  }
});

test('每页独立限额，跳过无可见内容的行，预览截断不改变复制内容', () => {
  const long = 'PRIVATE\t甲\u0001乙\u202e' + '🧪'.repeat(450) + 'END';
  const page = [long, '\u200b\ufeff', ...Array.from({length:30}, (_, i) => '第' + i + '项')].join('\r\n');
  for (const n of [2,3,4]) {
    const limit = Math.floor(48 / n);
    const options = {paths:images.slice(0,n), content:Array(n).fill(page)};
    const run = attempt({...options, choice:pick('page-1-line-1')});
    const ids = menuIds(run);
    assert.ok(Buffer.byteLength(JSON.stringify(run.get('choose')[0][0])) <= 32768);
    assert.equal(ids.length, 2 + n * (limit + 1));
    for (let i = 1; i <= n; i++) {
      const prefix = 'page-' + i + '-line-';
      assert.ok(ids.includes('page-' + i));
      assert.deepEqual(ids.filter(id => id.startsWith(prefix)),
        [prefix + 1, ...Array.from({length:limit - 1}, (_, k) => prefix + (k + 3))]);
    }
    for (const item of run.get('choose')[0][0].items) {
      const preview = item.label + (item.description ?? '');
      assert.doesNotMatch(preview, /END|[\p{Cc}\p{Cf}\u2028\u2029\ud800-\udfff]/u);
      assert.ok(item.label.length <= 256 && (item.description ?? '').length <= 512);
    }
    assert.deepEqual(run.get('write'), expectedWrite(long));
    stopped({...options, choice:pick('page-1-line-' + (limit + 2))}, 1);
  }
});

test('空白页保留在整批原文中但不能单选，全部空白不弹窗', () => {
  const blank = ' \r\n\t\u200b\ufeff';
  const content = [blank, texts[1]];
  const run = attempt({content});
  assert.deepEqual(menuIds(run), ['cancel','copy-all','page-2','page-2-line-1','page-2-line-3']);
  assert.deepEqual(run.get('write'), expectedWrite(content.join('\r\n\r\n')));
  stopped({content, choice:pick('page-1')}, 1);
  stopped({content:[blank,'']});
});

test('菜单前或确认后，目录、顺序、文件状态或同名图片内容变化都停止', () => {
  for (const round of [2,3]) {
    const menus = round - 2;
    for (const changed of [
      selection(pair, dir + '2'), selection([...pair].reverse()), selection([pair[0]]),
      selection([pair[0],images[2]]), null, failed,
    ]) {
      stopped({readSelection:n => n === round ? changed : selection(pair)}, menus);
    }
    stopped({stat:(path,n) => n === round && path === pair[1] ? 'missing' : 'file'}, menus);
    for (const replacement of [hashes([digests[0],digests[2]]), hashes([digests[0]]), failed]) {
      const run = stopped({hash:n => n === round ? replacement : hashes(digests.slice(0,2))}, menus);
      assert.equal(run.get('hash').length, round);
      assert.equal(run.result.state, 'selection_changed');
    }
  }
});

test('图片摘要必须按数量返回完整的小写十六进制，模糊或损坏的回执不进入识别', () => {
  const good = hashes(digests.slice(0,2));
  for (const response of [
    failed, {...good,code:1}, {...good,stdout:'{'}, {...good,stderr:'x'.repeat(32768)},
    {...good,stdout:good.stdout.replace('{','{"sha256":[],')},
    output({kind:'ocr',sha256:digests.slice(0,2)}), hashes(null), hashes(digests.slice(0,1)), hashes(digests),
    ...[null,'g'.repeat(64),'1'.repeat(63),digests[1].toUpperCase()].map(bad => hashes([digests[0],bad])),
  ]) {
    const run = stopped({hash:() => response});
    assert.equal(run.get('hash').length, 1);
    assert.deepEqual(run.get('ocr'), []);
  }
});

test('中间任意页识别失败、未回显预期摘要或输出超限都不能复制部分结果', () => {
  const ok = ocr(texts[1],digests[1]);
  for (const response of [
    failed, {...ok,code:1}, {...ok,stdout:'{'}, {...ok,stderr:'x'.repeat(32768)},
    ocr(texts[1], undefined), ocr(texts[1], digests[0]), ocr('PRIVATE\0', digests[1]),
    ocr('x'.repeat(32768), digests[1]), Object.assign(new Error('PRIVATE'), {code:'process_output_too_large'}),
  ]) {
    const run = stopped({paths:images, recognize:i => i === 1 ? response : ocr(texts[i],digests[i])});
    assert.equal(run.get('ocr').length, 2);
  }
});

test('整批 32768 个 UTF-16 单元包含页间 CRLF 分隔，多一个单元就不显示菜单', () => {
  const a = '🧪'.repeat(6000);
  const b = 'PRIVATE'.padEnd(32768 - 4 - a.length, 'x');
  const full = a + '\r\n\r\n' + b;
  assert.equal(full.length, 32768);
  assert.deepEqual(attempt({content:[a,b]}).get('write'), expectedWrite(full));
  assert.equal(stopped({content:[a,b + 'x']}).result.state, 'too_long');
});

test('取消、超时、伪造的菜单项和矛盾回执不写入，写入结果未确认不能重试', () => {
  for (const choice of [
    failed, null, pick('cancel'), {status:'cancelled',reason:'timeout'}, {status:'selected'},
    {...pick('copy-all'),reason:'cancelled'}, {status:'cancelled',id:'copy-all'},
    pick('line-1'), pick('page-3'), pick('page-2-line-2'), pick('page-02-line-1'), pick('page-1-line-0'),
  ]) stopped({choice}, 1);
  for (const write of [failed, null, {...receipt,written:false}, {...receipt,writeId:'bad'}]) {
    const run = attempt({write, notify:failed});
    assert.equal(run.result.ok, false);
    assert.equal(run.result.state, 'write_unconfirmed');
    assert.deepEqual(run.get('write'), expectedWrite(texts.slice(0,2).join('\r\n\r\n')));
  }
});
