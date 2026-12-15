// 在本机副本中填写可信的 raishot-gpui.exe 绝对路径。绑定参数始终为空对象。
const WORKER = '';
const IMAGE = /^.+\.(png|jpe?g|bmp|webp)$/i;

// 最多 32 次宿主调用。两次选区、两次程序检查、一次菜单和一次启动占用 6 次。
const MAX_FILES = 26;
const TOOLS = [
  ['pin', '贴到屏幕', '在鼠标附近显示图片', 1, 1, '--pin-file'],
  ['edit', '编辑图片', '在独立编辑器中打开', 1, 1, '--edit-file'],
  ['compare', '对比两张图片', '按选区顺序打开对比工具', 2, 2],
  ['collage', '拼图', '在拼图工具里调整顺序和布局', 2, MAX_FILES],
  ['pdf', '制作 PDF', '打开 PDF 工具，确认后再导出', 1, MAX_FILES],
  ['batch', '批量处理', '打开批量处理工具', 1, MAX_FILES],
];

function local(path, leaf) {
  if (typeof path !== 'string' || !/^[A-Za-z]:\\/.test(path) || path.length > 32767 ||
      /[\x00-\x1f\x7f-\x9f\u2028\u2029\u202a-\u202e\u2066-\u2069\ud800-\udfff]/u.test(path)) return false;
  const parts = path.slice(3).split('\\');
  return leaf.test(parts[parts.length - 1]) && parts.every(part =>
    part && part.length <= 255 && !/[. ]$|[<>:"/|?*]/.test(part) &&
    !/^(?:OneDrive|iCloud|Google Drive|Dropbox)/i.test(part) &&
    !/^(?:con|conin\$|conout\$|prn|aux|nul|com[0-9¹²³]|lpt[0-9¹²³]) *(?:\.|$)/i.test(part));
}

function read(ctx) {
  const {currentDirectory, selectedPaths} = ctx.desktop.explorerContext();
  if (!(currentDirectory === null || typeof currentDirectory === 'string') ||
      !Array.isArray(selectedPaths) || !selectedPaths.length || selectedPaths.length > MAX_FILES) return null;
  const paths = Array.from(selectedPaths);
  if (!paths.every(path => local(path, IMAGE)) ||
      new Set(paths.map(path => path.toLowerCase())).size !== paths.length) return null;
  return {currentDirectory, selectedPaths: paths};
}

function recheck(ctx, before) {
  const now = ctx.desktop.explorerContext();
  if (now?.currentDirectory !== before.currentDirectory || !Array.isArray(now.selectedPaths) ||
      now.selectedPaths.length !== before.selectedPaths.length ||
      !before.selectedPaths.every((path, i) => path === now.selectedPaths[i])) throw new Error('selection_changed');
  return now;
}

function isFile(ctx, path) {
  try { return ctx.fs.stat(path)?.kind === 'file'; } catch { return false; }
}

function stop(ctx, state, message) {
  if (message) {
    try { ctx.ui.notify({title:'图片工具', level:'warning', message}); } catch { /* 不重试。 */ }
  }
  return {ok:false, state};
}

function chosen(reply) {
  if (!reply || typeof reply !== 'object' || Array.isArray(reply) || Reflect.ownKeys(reply).length !== 2) return null;
  const status = Object.getOwnPropertyDescriptor(reply, 'status')?.value;
  return status === 'selected' ? Object.getOwnPropertyDescriptor(reply, 'id')?.value : null;
}

// 组合操作每次读取都要和最初的有序选区相符，默认只允许单选。
function runExtra(ctx, original, run) {
  const scope = {
    apiVersion:1, input:{}, fs:ctx.fs, process:ctx.process, clipboard:ctx.clipboard,
    desktop:{explorerContext:() => recheck(ctx, original)},
    ui:{
      choose: options => ctx.ui.choose({...options, timeoutMs:14000}),
      notify: options => ctx.ui.notify(options),
    },
  };
  try { return run(scope); }
  catch { return stop(ctx, 'unconfirmed', '未收到完整处理结果，请先核对目标。'); }
}

export function runImageMenu(ctx, worker, extra = []) {
  if (!worker && !extra.length) return stop(ctx, 'disabled');
  const input = ctx?.input;
  if (!input || typeof input !== 'object' || Array.isArray(input) || Reflect.ownKeys(input).length ||
      (worker && !local(worker, /^raishot-gpui\.exe$/i))) return stop(ctx, 'invalid_input');
  if (ctx.apiVersion !== 1 || typeof ctx.desktop?.explorerContext !== 'function' ||
      typeof ctx.fs?.stat !== 'function' || typeof ctx.ui?.choose !== 'function') {
    return stop(ctx, 'unavailable', '请检查选区、文件状态和菜单功能。');
  }
  let original;
  try { original = read(ctx); } catch { /* 目标窗口不可用。 */ }
  if (!original) return stop(ctx, 'invalid_selection', '请在资源管理器中选择 1 到 26 张本地 PNG、JPEG、BMP 或 WebP 图片。');
  const paths = original.selectedPaths;
  const n = paths.length;
  const canLaunch = worker && typeof ctx.process?.start === 'function' && isFile(ctx, worker);
  const tools = canLaunch ? TOOLS.filter(([, , , min, max]) => min <= n && n <= max) : [];
  const additions = extra.filter(item => n <= (item.maxFiles ?? 1) &&
    (!item.pngOnly || paths.every(path => /\.png$/i.test(path))));
  const items = [{id:'cancel', label:'取消'}];
  for (const {id, label, description} of additions) items.push({id, label, description});
  for (const [id, label, description] of tools) items.push({id, label, description});
  if (items.length === 1) return stop(ctx, 'unavailable', '当前选区没有可用工具，请核对图片类型和程序位置。');

  let id;
  try { id = chosen(ctx.ui.choose({title:'图片工具 · 已选 ' + n + ' 张', items, timeoutMs:10000})); }
  catch { return stop(ctx, 'menu_failed', '未能打开选择窗口。'); }
  if (!id || id === 'cancel') return stop(ctx, 'cancelled');
  const addition = additions.find(item => item.id === id);
  if (addition) return runExtra(ctx, original, addition.run);
  const tool = tools.find(row => row[0] === id);
  if (!tool) return stop(ctx, 'cancelled');

  try { recheck(ctx, original); }
  catch { return stop(ctx, 'selection_changed', '窗口、目录或图片顺序已变化，未启动工具。'); }
  if (!isFile(ctx, worker) || !paths.every(path => isFile(ctx, path))) {
    return stop(ctx, 'unavailable', '程序或图片不可用，未启动工具。');
  }
  const args = tool[5] ? [tool[5], paths[0]] : ['--open-tool', id, ...paths];
  try {
    // 独立程序只确认进程创建，不等待用户关闭窗口或声称编辑已完成。
    const pid = ctx.process.start(worker, args)?.pid;
    if (Number.isInteger(pid) && pid > 0 && pid <= 0xffffffff) return {ok:true, state:'started', tool:id, count:n};
  } catch { /* 不自动重新打开窗口。 */ }
  // 选满 26 张时，启动是最后一次可用的宿主调用。
  return stop(ctx, 'start_unconfirmed', n < MAX_FILES ? '无法确认启动结果，请先检查是否已有工具窗口。' : null);
}

export function main(ctx) {
  return runImageMenu(ctx, WORKER);
}
