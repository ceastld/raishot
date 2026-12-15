import assert from 'node:assert/strict';
import test from 'node:test';
import {main, runImageMenu} from '../examples/image-tools/main.mjs';

// 仅使用合成路径和同步替身，无需打开资源管理器、文件或图形进程。
const worker = 'D:\\PRIVATE 工具\\raishot-gpui.exe';
const directory = 'C:\\PRIVATE 图片';
const first = directory + '\\图 2 & $() ; 100%!.PNG';
const second = directory + '\\图 1 (对照).jpg';
const pair = [first, second];
const group = [...pair, directory + '\\原图.jpeg', directory + '\\原图.bmp', directory + '\\原图.WeBp'];
const many = n => Array.from({length:n}, (_, i) => directory + '\\图 ' + (n - i) + '.png');
const snapshot = paths => ({currentDirectory:directory, selectedPaths:paths});
const selected = id => ({status:'selected', id});
const failure = new Error('PRIVATE 原始错误 ' + first);

function reply(value) {
  if (value instanceof Error) throw value;
  return value;
}

function attempt({
  paths = [first], before = snapshot(paths), after = before, action = 'pin', choice = selected(action),
  entry = runImageMenu, program = worker, input = {}, apiVersion = 1, stat = () => 'file',
  receipt = {pid:481}, notice,
} = {}) {
  const events = [];
  let chosen = false;
  const calls = name => events.filter(event => event.name === name).map(event => event.args);
  function log(name, ...args) { events.push({name, args}); }
  function unexpected() { log('unexpected'); throw failure; }
  const ctx = {
    apiVersion, input,
    desktop:{
      explorerContext() {
        log('selection');
        return reply(chosen ? after : before);
      },
      captureRaiShotResult:unexpected,
    },
    fs:{stat(path) {
      log('stat', path, chosen);
      return {kind:reply(stat(path, chosen))};
    }},
    ui:{
      choose(menu) { log('menu', menu); chosen = true; return reply(choice); },
      notify(info) { log('notice', info); return reply(notice); },
    },
    process:{
      start(...args) { log('start', ...args); return reply(receipt); },
      capture:unexpected, run:unexpected,
    },
  };
  const result = entry(ctx, program);
  assert.equal(typeof result?.ok, 'boolean', '应同步返回动作状态');
  assert.doesNotMatch(JSON.stringify([result, calls('menu'), calls('notice')]), /PRIVATE|原始错误|[a-z]:\\\\/i);
  assert.equal(calls('unexpected').length, 0, '不得回退到截图或其他进程入口');
  return {result, calls, order:events.map(e => e.name)};
}

function stopped(options) {
  const run = attempt(options);
  assert.equal(run.result.ok, false);
  assert.equal(run.calls('start').length, 0);
  return run;
}

test('默认包禁用，绑定输入不能指定程序、选区、动作或绕过确认', () => {
  const disabled = stopped({entry:main});
  assert.equal(disabled.result.state, 'disabled');
  assert.equal(disabled.calls('selection').length, 0);
  stopped({entry:main, input:{worker}});
  for (const input of [{worker}, {paths:[first]}, {action:'edit'}, {args:['--capture']}, [], null]) {
    stopped({input});
  }
  stopped({apiVersion:2});
  for (const program of ['', 'raishot-gpui.exe', 'D:\\raishot-cli.exe', 'D:\\raishot.exe',
    'D:\\raishot-gpui.exe --capture', 'D:\\OneDrive\\raishot-gpui.exe', '\\\\server\\share\\raishot-gpui.exe']) {
    stopped({program});
  }
});

test('按单选、双选和多选列出工具，取消始终排首位，严格传递独立参数和选中顺序', () => {
  for (const [paths, tools] of [
    [[first], ['pin','edit','pdf','batch']],
    [pair, ['compare','collage','pdf','batch']],
    [group, ['collage','pdf','batch']],
    [many(26), ['collage','pdf','batch']],
  ]) {
    for (const action of tools) {
      const {result, calls, order} = attempt({paths, action});
      assert.equal(result.ok, true, action);
      assert.equal(result.state, 'started');
      assert.equal(result.tool, action);
      assert.equal(result.count, paths.length);
      assert.ok(order.length <= 32, '成功启动不得超出 32 次宿主调用上限');
      assert.equal(calls('menu').length, 1);
      const ids = calls('menu')[0][0].items.map(item => item.id);
      assert.equal(ids[0], 'cancel');
      assert.deepEqual(ids.slice(1).sort(), [...tools].sort());
      const args = action === 'pin' || action === 'edit' ? ['--' + action + '-file', ...paths] : ['--open-tool', action, ...paths];
      assert.deepEqual(calls('start'), [[worker, args]]);
      assert.equal(calls('selection').length, 2);
      assert.ok(order.indexOf('selection') < order.indexOf('menu'));
      assert.ok(order.indexOf('menu') < order.lastIndexOf('selection'));
      assert.ok(order.lastIndexOf('selection') < order.indexOf('start'));
      assert.ok(order.lastIndexOf('stat') < order.indexOf('start'));
      const checks = calls('stat');
      assert.deepEqual(checks.filter(([path]) => path === worker), [[worker, false], [worker, true]]);
      assert.deepEqual(checks.filter(([path]) => path !== worker), paths.map(path => [path, true]));
    }
  }
});

test('超量、多重选择同一文件、非图片和非本地路径均不启动，也不截取有效子集', () => {
  for (const paths of [[], many(27), [first, first], [first, first.toLowerCase()], [first, 'D:\\PRIVATE.txt'],
    [null], [''], ['--capture'], ['relative.png'], ['\\\\server\\share\\a.png'], ['D:\\PRIVATE\\..\\a.png'],
    ['D:\\OneDrive - account\\a.png'], ['D:\\PRIVATE.png:stream.png'], ['D:\\PRIVATE.png.exe'],
    ['D:\\PRIVATE\0.png'], ['D:\\PRIVATE" --capture.png']]) {
    stopped({paths, action:'pdf'});
  }
  for (const before of [failure, null, {}, {currentDirectory:directory, selectedPaths:first}]) {
    stopped({before});
  }
});

test('取消、关闭、失焦、未提供的菜单项和伪造的命令都不能启动程序', () => {
  for (const choice of [selected('cancel'), {status:'cancelled', reason:'dismissed'},
    {status:'cancelled', reason:'timeout'}, failure, null, {}, {id:'pin'}, selected('--capture'),
    {...selected('pin'), args:['--capture']}, selected('unknown'), selected('compare'), selected('collage')]) {
    stopped({choice});
  }
  stopped({paths:pair, action:'pin'});
  stopped({paths:pair, action:'edit'});
  stopped({paths:group, action:'compare'});
});

test('确认后复核原窗口目录和完整有序选区，任何变化都停止', () => {
  for (const after of [failure, null, snapshot([]), snapshot([second, first]), snapshot([first]),
    snapshot([first, second.toLowerCase()]), snapshot([first, directory + '\\changed.png']),
    {currentDirectory:'D:\\PRIVATE', selectedPaths:pair}]) {
    const run = stopped({paths:pair, action:'compare', after});
    assert.equal(run.calls('menu').length, 1);
    assert.equal(run.calls('selection').length, 2);
  }
});

test('程序或任一输入不可读，包括确认后文件消失，均不启动', () => {
  for (const problem of ['missing', 'directory', 'other', failure]) {
    for (const target of [worker, second]) {
      stopped({paths:pair, action:'compare', stat:path => path === target ? problem : 'file'});
      const run = stopped({paths:pair, action:'pdf',
        stat:(path, chosen) => chosen && path === target ? problem : 'file'});
      assert.equal(run.calls('menu').length, 1);
    }
  }
});

test('进程启动回执缺失或无效时不宣告成功，不重试或泄漏异常信息', () => {
  for (const receipt of [failure, null, {}, {pid:false}, {pid:0}, {pid:-1}, {pid:2.5}, {pid:'481'},
    {pid:NaN}, {pid:0x100000000}, {get pid() { throw failure; }}]) {
    const run = attempt({receipt, notice:failure});
    assert.equal(run.result.ok, false);
    assert.equal(run.result.state, 'start_unconfirmed');
    assert.notEqual(run.result.retryAllowed, true);
    assert.deepEqual(run.calls('start'), [[worker, ['--pin-file', first]]]);
  }
  for (const count of [25, 26]) {
    const paths = many(count);
    const run = attempt({paths, action:'pdf', receipt:null, notice:failure});
    assert.equal(run.result.state, 'start_unconfirmed');
    assert.deepEqual(run.calls('start'), [[worker, ['--open-tool', 'pdf', ...paths]]]);
    assert.equal(run.calls('notice').length, count === 26 ? 0 : 1);
    assert.ok(run.order.length <= 32, '启动结果未确认时也不得超出调用上限');
  }
});
