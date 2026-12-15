import { CLI, TOO_LONG, MAX_OUTPUT_UNITS, exact, local, recognize, visible, chooseText, write, finish } from './main.mjs';

// 四张时三次选区与文件状态检查、三次摘要、四次 OCR 和确认写入等共 26 次宿主调用。
// 图片菜单还会使用 3 次。识别共用 20 秒，每次摘要最多 3 秒，预览最多 15 秒。
const MAX_IMAGES = 4;
const IMAGE = /^.+\.(png|jpe?g|bmp|webp)$/i;

function selection(ctx) {
  const {currentDirectory, selectedPaths} = ctx.desktop.explorerContext();
  if (!(currentDirectory === null || typeof currentDirectory === 'string') ||
      !Array.isArray(selectedPaths) || !selectedPaths.length || selectedPaths.length > MAX_IMAGES) return null;
  const paths = Array.from(selectedPaths);
  if (!paths.every(path => local(path, IMAGE)) ||
      new Set(paths.map(path => path.toLowerCase())).size !== paths.length ||
      !paths.every(path => ctx.fs.stat(path)?.kind === 'file')) return null;
  return {currentDirectory, paths};
}

function digests(ctx, paths) {
  const p = ctx.process.capture(CLI, ['--ocr-inputs-json', ...paths], {timeoutMs: 3000, allowNonZero: true});
  if (p?.code !== 0 || typeof p.stdout !== 'string' || typeof p.stderr !== 'string' ||
      p.stdout.length + p.stderr.length > 4096) return null;
  const r = JSON.parse(p.stdout);
  if (!exact(r, ['kind', 'sha256']) || r.kind !== 'ocr_inputs' || !Array.isArray(r.sha256) ||
      r.sha256.length !== paths.length || !r.sha256.every(s => typeof s === 'string' && /^[0-9a-f]{64}$/.test(s)) ||
      JSON.stringify(r) !== p.stdout.trim()) return null;
  return r.sha256;
}

function unchanged(ctx, original, hashes) {
  try {
    const now = selection(ctx);
    if (!now || now.currentDirectory !== original.currentDirectory ||
        now.paths.length !== original.paths.length || now.paths.some((path, i) => path !== original.paths[i])) return false;
    const current = digests(ctx, now.paths);
    return current !== null && current.every((hash, i) => hash === hashes[i]);
  } catch { return false; }
}

export function main(ctx) {
  if (!CLI) return finish(ctx, 'disabled');
  if (!local(CLI, /^raishot-cli\.exe$/i) || !exact(ctx?.input, [])) return finish(ctx, 'invalid_input');
  if (ctx.apiVersion !== 1 || typeof ctx.desktop?.explorerContext !== 'function' ||
      typeof ctx.fs?.stat !== 'function' || typeof ctx.process?.capture !== 'function' ||
      typeof ctx.ui?.choose !== 'function' || typeof ctx.clipboard?.writeText !== 'function') {
    return finish(ctx, 'unavailable', '请检查脚本宿主是否支持选图、识字预览和剪贴板写入。');
  }
  let original;
  try { original = selection(ctx); } catch { /* 只使用触发动作时的资源管理器窗口。 */ }
  if (!original) return finish(ctx, 'invalid_selection', '请选中 1 至 4 张本地 PNG、JPEG、BMP 或 WebP 图片。');
  const {paths} = original;
  let hashes;
  try {
    if (ctx.fs.stat(CLI)?.kind !== 'file') return finish(ctx, 'cli_unavailable', '请检查命令行工具的位置。');
    hashes = digests(ctx, paths);
  } catch { /* 不展示原始路径或错误。 */ }
  if (!hashes) return finish(ctx, 'inputs_unconfirmed', '无法核对图片，请检查大小及 CLI 是否支持 --ocr-inputs-json。');

  const pages = [];
  let units = 4 * (paths.length - 1); // 每两张图片之间加两个 CRLF。
  for (let i = 0; i < paths.length; i++) {
    let text;
    try { text = recognize(ctx, paths[i], hashes[i], Math.floor(20000 / paths.length)); }
    catch { /* 任意一张识别失败都停止整批。 */ }
    if (text == null) return finish(ctx, 'ocr_failed', '未能核对或识别图 ' + (i + 1) + '，本次没有复制。');
    if (text === TOO_LONG || (units += text.length) > MAX_OUTPUT_UNITS) {
      return finish(ctx, 'too_long', '识别结果过长，未复制。请减少图片数量或缩小选区。');
    }
    pages.push(text);
  }
  if (!pages.some(visible)) return finish(ctx, 'empty', '没有识别到文字。');
  const changed = () => finish(ctx, 'selection_changed', '图片、顺序或原窗口已变化或无法核对，本次没有复制。');
  if (!unchanged(ctx, original, hashes)) return changed();
  let selected;
  try { selected = chooseText(ctx, pages, '选图识字 · ' + paths.length + ' 张'); }
  catch { return finish(ctx, 'confirmation_failed', '无法显示识字预览，本次没有复制。'); }
  if (selected === undefined) return finish(ctx, 'cancelled');
  if (!unchanged(ctx, original, hashes)) return changed();
  return write(ctx, selected) ? finish(ctx, 'copied', '已复制所选文字。') :
    finish(ctx, 'write_unconfirmed', '未能确认复制结果，请检查剪贴板。');
}
