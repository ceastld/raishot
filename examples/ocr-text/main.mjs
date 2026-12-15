// 在自己的本地副本中填写受信任的 raishot-cli.exe 绝对路径，反斜杠写成两个。
// 只读取原窗口的选区。绝不模拟复制，也不把文件名或识别结果写进通知和运行记录。
const CLI = '';
// 进程采集另有 64 KiB 字节上限。为脚本引擎校验和写入长文本留出执行时间。
const MAX_OUTPUT_UNITS = 32768;
const TOO_LONG = Symbol('too_long');
const CANCELLED = Symbol('cancelled');

function exact(value, keys) {
  return value !== null && typeof value === 'object' && !Array.isArray(value) &&
    Reflect.ownKeys(value).length === keys.length &&
    keys.every(key => Object.prototype.hasOwnProperty.call(value, key));
}

function local(path, leaf) {
  if (typeof path !== 'string' || !/^[A-Za-z]:\\/.test(path) || path.length > 32767 ||
      /[\x00-\x1f\x7f-\x9f\u2028\u2029\u202a-\u202e\u2066-\u2069\ud800-\udfff]/u.test(path)) return false;
  const parts = path.slice(3).split('\\');
  return leaf.test(parts[parts.length - 1]) && parts.every(part =>
    part && part.length <= 255 && !/[. ]$|[<>:"/|?*]/.test(part) &&
    !/^(?:OneDrive|iCloud|Google Drive|Dropbox)/i.test(part) &&
    !/^(?:con|conin\$|conout\$|prn|aux|nul|com[0-9¹²³]|lpt[0-9¹²³]) *(?:\.|$)/i.test(part));
}

function selection(ctx) {
  const {currentDirectory, selectedPaths} = ctx.desktop.explorerContext();
  if (!(currentDirectory === null || typeof currentDirectory === 'string') ||
      !Array.isArray(selectedPaths) || selectedPaths.length !== 1) return null;
  const path = selectedPaths[0];
  if (!local(path, /^.+\.(png|jpe?g|bmp|webp)$/i) || ctx.fs.stat(path)?.kind !== 'file') return null;
  return {currentDirectory, path};
}

function readOcr(ctx, args, timeoutMs, fields, accept) {
  let p;
  try {
    p = ctx.process.capture(CLI, args, {timeoutMs, allowNonZero: true});
  } catch (error) {
    return error?.code === 'process_output_too_large' ? TOO_LONG : null;
  }
  if (typeof p?.stdout !== 'string' || typeof p.stderr !== 'string') return null;
  if (p.stdout.length + p.stderr.length > MAX_OUTPUT_UNITS) return TOO_LONG;
  const result = JSON.parse(p.stdout);
  if (!exact(result, fields) || result.provider !== 'windows') return null;
  // CLI 输出单行紧凑 JSON。回写比对可发现重名键，无须逐个扫描或替换转义符。
  if (JSON.stringify(result) !== p.stdout.trim()) return null;
  const text = accept(p.code, result);
  if (text === CANCELLED) return text;
  if (typeof text !== 'string' || /[\x00\ud800-\udfff]/u.test(text)) return null;
  return text;
}

function recognize(ctx, path, digest, timeoutMs = digest ? 12000 : 20000) {
  const args = ['--ocr-file', path, '--ocr-provider', 'windows', '--ocr-text-json'];
  const fields = ['kind', 'provider', 'text'];
  if (digest !== undefined) {
    if (typeof digest !== 'string' || !/^[0-9a-f]{64}$/.test(digest)) return null;
    args.push('--ocr-expected-sha256', digest);
    fields.push('input_sha256');
  }
  return readOcr(ctx, args, timeoutMs, fields, (code, r) =>
    code === 0 && r.kind === 'ocr' && (!digest || r.input_sha256 === digest) ? r.text : null);
}

// 单独判断可见性。用户选择复制时仍保留原始字符。
function visible(text) {
  return /[^\s\p{Cc}\p{Cf}]/u.test(text);
}

// 预览只显示开头，不让换行、方向控制符或其他不可见字符改变菜单结构。
function excerpt(line) {
  const cleaned = line.replace(/[\p{Cc}\p{Cf}]/gu, ' ').trim();
  const head = cleaned.slice(0, 100).replace(/[\ud800-\udbff]$/, '');
  return head + (head.length < cleaned.length ? '…（仅预览开头）' : '');
}

// 给每张图片相同的行数预算。菜单共用 32 KiB，写入时始终按 ID 取回原文。
function chooseText(ctx, pages, title) {
  const multiple = pages.length > 1;
  const limit = Math.floor(48 / pages.length);
  const text = pages.join('\r\n\r\n');
  const all = {id: 'copy-all', label: multiple ? '合并复制全部文字' : '复制全文'};
  const items = [{id: 'cancel', label: '取消'}, all];
  const copies = new Map([[all.id, text]]);
  const blank = [];
  const hidden = s => /\p{Cf}/u.test(s) ? '（含隐藏字符）' : '';
  let more = false;
  let total = 0;
  for (let index = 0; index < pages.length; index++) {
    const page = pages[index];
    const number = index + 1;
    if (!visible(page)) { blank.push(number); continue; }
    const lines = page.split(/\r\n|[\r\n\u2028\u2029]/);
    total += lines.length;
    const pageId = 'page-' + number;
    if (multiple) {
      items.push({id: pageId, label: '复制图 ' + number + ' 全文' + hidden(page),
        description: lines.length + ' 行 · ' + excerpt(lines.find(visible))});
      copies.set(pageId, page);
    }
    let listed = 0;
    for (let n = 0; n < lines.length; n++) {
      const line = lines[n];
      if (!visible(line)) continue;
      if (listed === limit) { more = true; break; }
      listed++;
      const id = (multiple ? pageId + '-' : '') + 'line-' + (n + 1);
      const label = '复制' + (multiple ? '图 ' + number + ' · ' : '') + '第 ' + (n + 1) + ' 行' + hidden(line);
      items.push({id, label, description: excerpt(line)});
      copies.set(id, line);
    }
  }
  if (blank.length) all.label += '（图 ' + blank.join('、') + ' 无文字）';
  all.description = (multiple ? '按选区顺序，图片间隔一空行。' : '共 ' + total + ' 行。') +
    (more ? (multiple ? '每图' : '') + '仅列前 ' + limit + ' 个非空行。' : '') +
    (hidden(text) ? '原文含隐藏字符。' : '') + '将覆盖等待期间新复制的内容。';
  const choice = ctx.ui.choose({
    title: title + ' · 复制会替换当前剪贴板', placeholder: '搜索下方预览', items, timeoutMs: 15000,
  });
  return exact(choice, ['status', 'id']) && choice.status === 'selected' ? copies.get(choice.id) : undefined;
}

function write(ctx, text) {
  try {
    // 仅请求遵守标记的采集器忽略此次写入，剪贴板内容不会自动过期。
    const receipt = ctx.clipboard.writeText(text, {excludeFromHistory: true});
    return exact(receipt, ['written', 'sequenceNumber', 'writeId']) && receipt.written === true &&
      Number.isInteger(receipt.sequenceNumber) && receipt.sequenceNumber >= 0 && receipt.sequenceNumber <= 0xffffffff &&
      typeof receipt.writeId === 'string' && /^[0-9a-f]{32}$/.test(receipt.writeId);
  } catch { return false; } // 写入可能已经生效，不能自动重试。
}

function finish(ctx, state, message) {
  const ok = state === 'copied';
  if (message) {
    try { ctx.ui.notify({title: 'RaiShot 选图识字', message, level: ok ? 'success' : 'warning'}); }
    catch { /* 通知失败不会改变写入结果。 */ }
  }
  return {ok, state};
}

export function main(ctx) {
  if (!CLI) return finish(ctx, 'disabled');
  if (!local(CLI, /^raishot-cli\.exe$/i) || !exact(ctx?.input, [])) return finish(ctx, 'invalid_input');
  if (ctx.apiVersion !== 1 || typeof ctx.desktop?.explorerContext !== 'function' ||
      typeof ctx.fs?.stat !== 'function' || typeof ctx.process?.capture !== 'function' ||
      typeof ctx.ui?.choose !== 'function' || typeof ctx.clipboard?.writeText !== 'function') {
    return finish(ctx, 'unavailable', '请检查脚本环境是否支持选区、文件、进程、选择窗口和剪贴板。');
  }
  let original;
  try { original = selection(ctx); } catch { /* 当前没有可用的文件系统选区。 */ }
  if (!original) return finish(ctx, 'invalid_selection', '请在资源管理器里选中一张本地 PNG、JPEG、BMP 或 WebP 图片。');

  let text;
  try {
    if (ctx.fs.stat(CLI)?.kind !== 'file') return finish(ctx, 'cli_unavailable', '请检查命令行工具的位置。');
    text = recognize(ctx, original.path);
  } catch { /* 诊断正文可能包含文件名。 */ }
  if (text === TOO_LONG) return finish(ctx, 'too_long', '识别结果过长，未复制。请用命令行获取全文。');
  if (text == null) return finish(ctx, 'ocr_failed', '未取得完整识别结果。请核对 CLI 版本、系统 OCR 语言包和图片大小。');
  if (!visible(text)) return finish(ctx, 'empty', '没有识别到文字，剪贴板保持不变。');

  let choice;
  try {
    choice = ctx.ui.choose({
      title: '已识别图片文字，是否复制？',
      items: [
        {id: 'cancel', label: '取消'},
        {id: 'copy', label: '复制识别原文', description:
          '将替换剪贴板，包括等待期间新复制的内容。' + (/\p{Cf}/u.test(text) ? '原文含隐藏字符。' : '')},
      ],
      timeoutMs: 20000,
    });
  } catch { return finish(ctx, 'confirmation_failed', '未能确认，本次没有复制。'); }
  if (!exact(choice, ['status', 'id']) || choice.status !== 'selected' || choice.id !== 'copy') {
    return finish(ctx, 'cancelled');
  }
  let current;
  try { current = selection(ctx); } catch { /* 不重新激活已失焦的窗口。 */ }
  if (!current || original.path !== current.path || original.currentDirectory !== current.currentDirectory) {
    return finish(ctx, 'selection_changed', '原窗口、选区或图片已不可用，本次没有复制。');
  }

  if (write(ctx, text)) return finish(ctx, 'copied', '已复制图片中的文字。');
  return finish(ctx, 'write_unconfirmed', '未能确认复制结果，请检查剪贴板。');
}

export { CLI, TOO_LONG, CANCELLED, MAX_OUTPUT_UNITS, exact, local, readOcr, recognize, visible, chooseText, write, finish };
