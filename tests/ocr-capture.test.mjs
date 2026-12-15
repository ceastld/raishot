import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import test from 'node:test';

// 只在内存替换程序位置、截图模式和相对导入。所有路径都是合成值，不启动程序也不访问剪贴板。
const read = name => readFileSync(new URL('../examples/ocr-text/' + name, import.meta.url), 'utf8');
const common = read('main.mjs');
const capture = read('capture.mjs');
const setting = /^const CLI = '';$/gm;
const modeSetting = /^const CAPTURE_MODE = 'memory';$/gm;
const dependency = /(['"])\.\/main\.mjs\1/g;
const asUrl = code => 'data:text/javascript;base64,' + Buffer.from(code).toString('base64');
assert.equal(common.match(setting)?.length, 1);
assert.equal(capture.match(dependency)?.length, 1);
assert.equal(capture.match(modeSetting)?.length, 1);
async function load(program, mode = 'memory') {
  const code = program ? common.replace(setting, () => 'const CLI = ' + JSON.stringify(program) + ';') : common;
  const configured = mode === 'file' ? capture.replace(modeSetting, "const CAPTURE_MODE = 'file';") : capture;
  const source = configured.replace(dependency, () => JSON.stringify(asUrl(code)));
  return (await import(asUrl(source))).main;
}

const cli = 'D:\\PRIVATE & 工具\\raishot-cli.exe';
const memoryEntry = await load(cli);
const fileEntry = await load(cli, 'file');
const original = await load(undefined, 'file');
const requestId = '3abe'.repeat(8);
const sha = '91f0'.repeat(16);
const path = 'D:\\PRIVATE & 样本\\raishot-results\\capture-' + requestId + '\\image.png';
const image = {path, fileName:'image.png', format:'png', width:180, height:96, byteLength:'12345', sha256:sha};
const ready = {status:'completed', requestId, completionScope:'png_file_only', image,
  artifactVerified:true, imageEffectState:'confirmed', errorCode:null, warningCode:null,
  retention:'caller_owned_until_explicit_release', automaticClipboardWritten:false,
  automaticHistoryAdded:false, sourceAutoAdsorbVerified:false, sourceBusinessComplete:false,
  retryAllowed:false};
const released = {released:true, requestId, scope:'owned_png_file', sessionDirectoryRetained:true};
const help = {code:0, stdout:'Usage: --ocr-file PNG --ocr-text-json --ocr-expected-sha256 HEX\n', stderr:''};
const memoryFlag = '--capture-ocr-text-json';
const memoryOnly = {...help, stdout:'Usage: [' + memoryFlag + ']\n'};
const both = {...help, stdout:help.stdout + memoryOnly.stdout};
const receipt = {written:true, sequenceNumber:0, writeId:'ab'.repeat(16)};
const first = '  PRIVATE 订单 & ① 🧪 ';
const third = '\t总计  99.00 元  ';
const body = first + '\r\n\r\n' + third + '\r\n';
const failed = new Error('PRIVATE 原始诊断');
const pick = id => ({status:'selected', id});
const ocr = text => ({kind:'ocr', provider:'windows', text, input_sha256:sha});
const output = data => ({code:0, stdout:JSON.stringify(data) + '\n', stderr:''});
const completed = {kind:'capture_ocr', provider:'windows', status:'completed', text:body};
const cancelled = {...completed, status:'cancelled', text:null};

function attempt({
  entry = fileEntry, input = {}, stat = () => ({kind:'file'}), probe = help, shot = ready, release = released,
  withDesktop = true,
  process = output(ocr(body)), choice = pick('copy-all'), write = receipt, notify,
} = {}) {
  const calls = [];
  const record = (name, reply) => (...args) => {
    calls.push({name, args});
    if (reply instanceof Error) throw reply;
    return typeof reply === 'function' ? reply(...args) : reply;
  };
  const ctx = {
    input, apiVersion:1, fs:{stat:record('stat', stat)},
    desktop:{captureRaiShotResult:record('shot', shot), releaseRaiShotResult:record('release', release)},
    process:{capture(...args) {
      return args[1]?.[0] === '--help' ? record('probe', probe)(...args) : record('ocr', process)(...args);
    }},
    ui:{choose:record('choose', choice), notify:record('notify', notify)},
    clipboard:{writeText:record('write', write)},
  };
  if (!withDesktop) delete ctx.desktop;
  const result = entry(ctx);
  const get = name => calls.filter(call => call.name === name).map(call => call.args);
  assert.equal(typeof result?.ok, 'boolean');
  for (const name of ['probe', 'shot', 'release', 'ocr', 'choose', 'notify', 'write']) {
    assert.ok(get(name).length <= 1, name + ' 不能重复调用');
  }
  assert.doesNotMatch(JSON.stringify([result, get('notify')]), /PRIVATE|原始诊断|总计|订单|[a-z]:\\\\/i);
  return {result, get, order:calls.map(call => call.name)};
}

function memory(options = {}) {
  // 即使另一路径的能力可用，内存模式也不应触发文件截图或清理。
  const run = attempt({entry:memoryEntry, probe:both, process:output(completed), ...options});
  assert.deepEqual(run.get('shot'), []);
  assert.deepEqual(run.get('release'), []);
  for (const [program, args, opts] of run.get('ocr')) {
    assert.equal(program, cli);
    assert.deepEqual(args, [memoryFlag]);
    assert.equal(opts.allowNonZero, true);
    assert.equal(opts.timeoutMs, 35000);
  }
  return run;
}

test('默认内存模式无需 desktop，先查能力再框选一次，用户确认后写入全文或原始行', () => {
  for (const [id, text] of [['copy-all', body], ['line-3', third]]) {
    const {result, get, order} = memory({withDesktop:false, probe:memoryOnly, choice:pick(id)});
    assert.equal(result.ok, true);
    assert.equal(result.state, 'copied');
    assert.deepEqual(order.filter(name => name !== 'notify'), ['stat','probe','ocr','choose','write']);
    assert.deepEqual(get('stat'), [[cli]]);
    assert.deepEqual(get('probe')[0].slice(0,2), [cli, ['--help']]);
    const menu = get('choose')[0][0];
    assert.deepEqual(menu.items.map(item => item.id), ['cancel','copy-all','line-1','line-3']);
    assert.ok(get('probe')[0][2].timeoutMs + get('ocr')[0][2].timeoutMs + menu.timeoutMs < 60000);
    assert.deepEqual(get('write'), [[text, {excludeFromHistory:true}]]);
  }
});

test('未配置或探测失败时不截图，不能以输入选择模式，内存和文件模式互不回退', async () => {
  for (const options of [
    {entry:await load()}, {input:{mode:'file'}}, {stat:() => ({kind:'missing'})},
    {probe:help}, {probe:failed}, {probe:{...both, code:1}},
    {probe:{...help, stdout:memoryFlag + '-legacy', stderr:memoryFlag}},
  ]) {
    const {result,get} = memory(options);
    assert.equal(result.ok, false);
    for (const name of ['ocr','choose','write']) assert.deepEqual(get(name), []);
  }
  for (const options of [{probe:memoryOnly}, {probe:both, shot:failed}]) {
    const {result,get} = attempt(options);
    assert.equal(result.ok, false);
    for (const name of ['ocr','release','choose','write']) assert.deepEqual(get(name), []);
  }
});

test('内存截图只接受匹配退出码的完整取消回执，超时或矛盾回执不重试', () => {
  const cancel = {...output(cancelled), code:1};
  const run = memory({process:cancel});
  assert.equal(run.result.state, 'cancelled');
  assert.equal(run.result.ok, false);
  assert.equal(run.get('ocr').length, 1);
  for (const name of ['notify','choose','write']) assert.deepEqual(run.get(name), []);
  for (const process of [
    Object.assign(new Error('PRIVATE 原始诊断'), {code:'timeout', effectState:'unknown'}),
    output(cancelled), {...cancel, code:2}, {...output(completed), code:1},
    {...output({...cancelled, text:body}), code:1}, {...output({...cancelled, extra:true}), code:1},
    {...output(completed), stdout:'{'}, {...output(completed), stderr:'x'.repeat(32768)},
    {...output(completed), stdout:JSON.stringify(completed, null, 2)},
    {...output(completed), stdout:JSON.stringify(completed).replace('{','{"text":"PRIVATE",')},
    ...[{kind:'ocr'}, {provider:'ppocr'}, {status:'unknown'}, {extra:true}, {text:null},
      {text:'PRIVATE\0'}, {text:'\ud800'}, {text:'\t\r\n\u200d'}, {text:'x'.repeat(32768)}]
      .map(change => output({...completed, ...change})),
  ]) {
    const {result,get} = memory({process});
    assert.equal(result.ok, false);
    assert.notEqual(result.state, 'cancelled');
    assert.equal(get('ocr').length, 1);
    assert.equal(get('notify').length, 1);
    assert.deepEqual(get('choose'), []);
    assert.deepEqual(get('write'), []);
  }
});

test('内存识字在确认窗口取消或超时时不写入，写入回执不明时只提示一次', () => {
  for (const choice of [pick('cancel'), pick('line-2'), {status:'cancelled', reason:'timeout'}, failed]) {
    const {result,get} = memory({choice});
    assert.equal(result.ok, false);
    assert.equal(get('choose').length, 1);
    assert.deepEqual(get('write'), []);
  }
  const {result,get} = memory({write:failed});
  assert.equal(result.state, 'write_unconfirmed');
  assert.equal(get('notify').length, 1);
  assert.deepEqual(get('write'), [[body, {excludeFromHistory:true}]]);
});

test('没有可信 CLI、绑定覆盖配置或旧工具不支持文件摘要时，不启动截图', async () => {
  for (const options of [
    {entry:original}, {entry:await load('raishot-cli.exe', 'file')}, {input:{path}}, {input:{copy:true}}, {input:[]},
    {stat:() => ({kind:'missing'})}, {probe:failed}, {probe:{...help, code:1}},
    {probe:{...help, stdout:'--ocr-expected-sha256-legacy'}},
    {probe:{...help, stdout:'--ocr-file --ocr-text-json', stderr:help.stdout}},
  ]) {
    const {result, get} = attempt(options);
    assert.equal(result.ok, false);
    for (const name of ['shot', 'ocr', 'release', 'choose', 'write']) assert.deepEqual(get(name), []);
  }
});

test('先确认命令能力，按摘要识别，释放本次 PNG 后才显示预览，全文逐字复制一次', () => {
  const {result, get, order} = attempt();
  assert.equal(result.state, 'copied');
  assert.equal(result.ok, true);
  assert.equal(result.release, 'confirmed');
  assert.deepEqual(order.filter(name => !['notify','stat'].includes(name)),
    ['probe','shot','ocr','release','choose','write']);
  assert.ok(get('stat').some(([file]) => file === cli));
  const [program, probeArgs, probeOpts] = get('probe')[0];
  assert.equal(program, cli);
  assert.deepEqual(probeArgs, ['--help']);
  const [ocrProgram, args, options] = get('ocr')[0];
  assert.equal(ocrProgram, cli);
  assert.deepEqual(args, ['--ocr-file', path, '--ocr-provider', 'windows', '--ocr-text-json', '--ocr-expected-sha256', sha]);
  assert.equal(options.allowNonZero, true);
  assert.deepEqual(get('release'), [[requestId]]);
  const menu = get('choose')[0][0];
  assert.deepEqual(menu.items.map(i => i.id), ['cancel','copy-all','line-1','line-3']);
  assert.ok(probeOpts.timeoutMs + get('shot')[0][0].timeoutMs + options.timeoutMs + menu.timeoutMs < 60000);
  assert.deepEqual(get('write'), [[body, {excludeFromHistory:true}]]);
});

test('单行编号按原文计算，清理和截断仅影响菜单，不改变复制内容', () => {
  const long = 'PRIVATE\t甲\u0001乙\u202e' + '🧪'.repeat(450) + 'END';
  const text = long + '\r\n\u200b\u200d\ufeff\r\n' + third;
  for (const [id, content] of [['line-1',long], ['line-3',third], ['copy-all',text]]) {
    const {get} = attempt({process:output(ocr(text)), choice:pick(id)});
    const menu = get('choose')[0][0];
    assert.deepEqual(menu.items.map(i => i.id), ['cancel','copy-all','line-1','line-3']);
    assert.match(JSON.stringify(menu.items[2]), /甲/);
    assert.match(menu.items[2].label, /隐藏字符/);
    assert.match(menu.items[2].description, /仅预览开头/);
    assert.doesNotMatch(JSON.stringify(menu.items[2]), /END/);
    for (const item of menu.items) {
      assert.ok(item.label.length > 0 && item.label.length <= 256 && (item.description ?? '').length <= 512);
      assert.doesNotMatch(item.label + (item.description ?? ''), /[\x00-\x1f\x7f-\x9f\u2028\u2029\u202e\ud800-\udfff]/u);
    }
    assert.deepEqual(get('write'), [[content, {excludeFromHistory:true}]]);
  }
});

test('只展示前 48 个非空行，不能通过伪造结果选择隐藏行或空行', () => {
  const text = '\n' + Array.from({length:49}, (_, i) => 'PRIVATE 第' + (i + 1) + '项').join('\n');
  const process = output(ocr(text));
  const {get} = attempt({process, choice:pick('line-49')});
  assert.deepEqual(get('choose')[0][0].items.map(item => item.id),
    ['cancel', 'copy-all', ...Array.from({length:48}, (_, i) => 'line-' + (i + 2))]);
  assert.deepEqual(get('write'), [['PRIVATE 第48项', {excludeFromHistory:true}]]);
  for (const id of ['line-1','line-50','line-02','line-0','copy']) {
    assert.deepEqual(attempt({process, choice:pick(id)}).get('write'), []);
  }
});

test('连续 17 次完整的用户取消回执都静默结束，不要求脚本删除未核验文件', () => {
  const cancelled = {...ready, status:'cancelled', image:null, imageEffectState:'not_started',
    artifactVerified:false, errorCode:'user_cancelled'};
  // 会话名额由宿主管理。这里只验证脚本不请求删除、重试或写入。
  for (let i = 1; i <= 17; i++) {
    const run = attempt({shot:{...cancelled, requestId:i.toString(16).padStart(32, '0')}});
    assert.equal(run.result.state, 'cancelled');
    assert.equal(run.get('shot').length, 1);
    for (const name of ['ocr', 'release', 'choose', 'write', 'notify']) assert.deepEqual(run.get(name), []);
  }
  for (const change of [{status:'failed'}, {errorCode:'timeout'}, {imageEffectState:'unknown'},
    {image}, {artifactVerified:true}, {requestId:'bad'}, {warningCode:'worker_cleanup_failed'}]) {
    const {result,get} = attempt({shot:{...cancelled,...change}});
    assert.equal(result.ok,false);
    assert.notEqual(result.state,'cancelled');
    assert.equal(get('notify').length,1);
    for (const name of ['ocr', 'release', 'choose', 'write']) assert.deepEqual(get(name), []);
  }
});

test('未启动的会话上限和已完成的进程清理告警各自保留真实结果', () => {
  const blocked = attempt({shot:Object.assign(new Error('PRIVATE 原始诊断'),
    {effectState:'not_started', code:'capture_session_limit'})});
  assert.equal(blocked.result.state, 'session_limit');
  assert.equal(blocked.get('notify')[0][0].level, 'warning');
  for (const name of ['ocr', 'release', 'choose', 'write']) assert.deepEqual(blocked.get(name), []);
  const completed = attempt({shot:{...ready, warningCode:'worker_cleanup_failed'}});
  assert.equal(completed.result.state, 'copied');
  assert.deepEqual(completed.get('release'), [[requestId]]);
  assert.deepEqual(completed.get('write'), [[body, {excludeFromHistory:true}]]);
  assert.equal(completed.get('notify')[0][0].level, 'warning');
});

test('截图异常、结果未知、身份或文件不符不识别，不凭可疑回执删除临时图', () => {
  const unknown = {...ready, image:null, artifactVerified:false, imageEffectState:'unknown', errorCode:'process_timeout'};
  for (const shot of [
    failed, null, {...unknown, status:'cancelled'}, {...unknown, status:'failed'},
    {...ready, requestId:'bad'}, {...ready, completionScope:'clipboard'}, {...ready, artifactVerified:false},
    {...ready, automaticClipboardWritten:true}, {...ready, automaticHistoryAdded:true},
    {...ready, imageEffectState:'unknown'}, {...ready, retryAllowed:true}, {...ready, retention:'other'},
    {...ready, warningCode:'unknown_warning'}, {...ready, errorCode:'user_cancelled'},
    ...[{sha256:'BAD'}, {fileName:'other.png'}, {path:path.replace(requestId, 'f'.repeat(32))},
      {path:path.replace('raishot-results','other')}, {path:'\\\\server\\share\\image.png'},
      {path:path.replace('PRIVATE & 样本','OneDrive')}, {byteLength:'67108865'},
      {width:65536}, {width:8000,height:4001}].map(changes => ({...ready, image:{...image,...changes}})),
  ]) {
    const {get,result} = attempt({shot});
    assert.equal(result.ok, false);
    assert.equal(get('shot').length, 1);
    for (const name of ['ocr', 'release', 'choose', 'write']) assert.deepEqual(get(name), []);
  }
});

test('原图摘要必须匹配，异常、超量、缺字段和无可见文字都不能进入菜单', () => {
  const ok = ocr(body);
  for (const process of [
    failed, {...output(ok), code:1}, {...output(ok), stderr:'x'.repeat(32768)},
    {code:0,stdout:'{',stderr:''}, {...output(ok), stdout:JSON.stringify(ok).replace('{','{"input_sha256":"bad",')},
    ...[{input_sha256:undefined}, {input_sha256:'a'.repeat(64)}, {provider:'ppocr'}, {kind:'table'},
      {text:'PRIVATE\0'}, {text:'\ud800'}, {text:'\t\r\n\u200b\u200c\u200d\ufeff'}, {text:'x'.repeat(32768)}]
      .map(change => output({...ok,...change})),
  ]) {
    const {get,result} = attempt({process});
    assert.equal(result.ok, false);
    assert.equal(get('ocr').length, 1);
    assert.deepEqual(get('release'), [[requestId]]);
    assert.deepEqual(get('choose'), []);
    assert.deepEqual(get('write'), []);
  }
});

test('识别回执与诊断合计 32768 个 UTF-16 单元时允许复制，超出时释放图片并停止', () => {
  const text = first.padEnd(32768 - output(ocr('')).stdout.length, 'x');
  const limit = output(ocr(text));
  assert.equal(limit.stdout.length, 32768);
  const atLimit = attempt({process:limit});
  assert.deepEqual(atLimit.get('write'), [[text, {excludeFromHistory:true}]]);
  for (const process of [
    {...limit, stderr:'x'}, output(ocr(text + 'x')),
    Object.assign(new Error('PRIVATE 原始诊断'), {code:'process_output_too_large'}),
  ]) {
    const {result,get} = attempt({process});
    assert.equal(result.state, 'too_long');
    assert.deepEqual(get('release'), [[requestId]]);
    assert.deepEqual(get('choose'), []);
    assert.deepEqual(get('write'), []);
  }
});

test('确认窗口超时、用户取消和矛盾回执都不写入，也不重复释放', () => {
  for (const choice of [pick('cancel'), {status:'cancelled',reason:'timeout'}, {status:'cancelled',reason:'dismissed'},
    failed, null, {status:'cancelled',id:'copy-all'}, {...pick('copy-all'), reason:'timeout'}]) {
    const {get,result} = attempt({choice});
    assert.equal(result.ok, false);
    assert.deepEqual(get('release'), [[requestId]]);
    assert.deepEqual(get('write'), []);
  }
});

test('清理或通知异常不重新识别、复制或释放，写入未确认不报复制完成', () => {
  for (const release of [failed, null, {...released,requestId:'b'.repeat(32)}, {...released,scope:'other'},
    {...released,released:false}, {...released,sessionDirectoryRetained:false}]) {
    const {get,result} = attempt({release, notify:failed});
    assert.deepEqual(get('release'), [[requestId]]);
    assert.equal(get('shot').length, 1);
    assert.equal(get('ocr').length, 1);
    assert.deepEqual(get('write'), [[body, {excludeFromHistory:true}]]);
    assert.equal(result.ok, true);
    assert.equal(result.release, 'unknown');
    assert.equal(result.requestId, requestId);
    assert.equal(get('notify')[0][0].level, 'warning');
  }
  for (const write of [failed, null, {...receipt, written:false}, {...receipt, sequenceNumber:-1},
    {...receipt, writeId:undefined}, {...receipt, writeId:'A'.repeat(32)}]) {
    const {get,result} = attempt({write});
    assert.equal(result.ok, false);
    assert.equal(result.state, 'write_unconfirmed');
    assert.deepEqual(get('write'), [[body, {excludeFromHistory:true}]]);
    assert.deepEqual(get('release'), [[requestId]]);
  }
});
