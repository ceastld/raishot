import { CLI, TOO_LONG, CANCELLED, exact, local, readOcr, recognize, visible, chooseText, write } from './main.mjs';

// 默认仅调用指定的 CLI。已配置文件结果协议的宿主可在本地副本中显式改为 'file'。
const CAPTURE_MODE = 'memory';

function readScreen(ctx) {
  return readOcr(ctx, ['--capture-ocr-text-json'], 35000, ['kind', 'provider', 'status', 'text'], (code, r) => {
    if (r.kind !== 'capture_ocr') return null;
    if (code === 1 && r.status === 'cancelled' && r.text === null) return CANCELLED;
    return code === 0 && r.status === 'completed' ? r.text : null;
  });
}

// 只接受本次文件模式的结果。取消和失败由宿主管理，不能仅凭 image 为空就请求删图。
function envelope(r) {
  return exact(r, ['status', 'requestId', 'completionScope', 'image', 'errorCode', 'imageEffectState',
    'artifactVerified', 'automaticClipboardWritten', 'automaticHistoryAdded', 'sourceBusinessComplete',
    'sourceAutoAdsorbVerified', 'retention', 'warningCode', 'retryAllowed']) &&
    typeof r.requestId === 'string' && /^[0-9a-f]{32}$/.test(r.requestId) &&
    r.completionScope === 'png_file_only' && r.automaticClipboardWritten === false &&
    r.automaticHistoryAdded === false && r.sourceBusinessComplete === false &&
    r.sourceAutoAdsorbVerified === false && r.retryAllowed === false &&
    r.retention === 'caller_owned_until_explicit_release';
}

function verified(r) {
  const i = r.image;
  return r.status === 'completed' && r.artifactVerified === true && r.imageEffectState === 'confirmed' &&
    r.errorCode === null && [null, 'worker_cleanup_failed'].includes(r.warningCode) &&
    exact(i, ['path', 'fileName', 'format', 'width', 'height', 'byteLength', 'sha256']) &&
    i.fileName === 'image.png' && i.format === 'png' && local(i.path, /^image\.png$/) &&
    i.path.endsWith('\\raishot-results\\capture-' + r.requestId + '\\image.png') &&
    [i.width, i.height].every(n => Number.isInteger(n) && n > 0 && n <= 65535) &&
    i.width * i.height <= 32000000 && typeof i.byteLength === 'string' &&
    /^[1-9][0-9]{0,7}$/.test(i.byteLength) && Number(i.byteLength) >= 33 && Number(i.byteLength) <= 67108864 &&
    typeof i.sha256 === 'string' && /^[0-9a-f]{64}$/.test(i.sha256);
}

function release(ctx, id) {
  try {
    const r = ctx.desktop.releaseRaiShotResult(id);
    if (exact(r, ['released', 'requestId', 'scope', 'sessionDirectoryRetained']) &&
        r.released === true && r.requestId === id && r.scope === 'owned_png_file' &&
        r.sessionDirectoryRetained === true) return 'confirmed';
  } catch { /* 不按路径删除，也不重试。 */ }
  return 'unknown';
}

export function main(ctx) {
  let cleanup = 'not_attempted';
  let shot;
  function finish(state, message = '') {
    const result = {state, ok: state === 'copied', release: cleanup};
    if (cleanup === 'unknown') {
      result.requestId = shot.requestId;
      message += '临时截图可能仍保留。';
    }
    if (shot?.warningCode === 'worker_cleanup_failed' && cleanup !== 'not_attempted') {
      message += '截图进程可能尚未退出。';
    }
    if (message) {
      const level = result.ok && cleanup !== 'unknown' && !shot?.warningCode ? 'success' : 'warning';
      try { ctx.ui.notify({title: '框选识字', message, level}); } catch { /* 不回传异常正文。 */ }
    }
    return result;
  }
  function preview(text) {
    if (text === CANCELLED) return finish('cancelled');
    if (text === TOO_LONG) return finish('too_long', '识别结果过长，未复制。请缩小选区。');
    if (text == null) return finish('ocr_failed', '未能完成框选或文字识别，未复制。');
    if (!visible(text)) return finish('empty', '没有识别到文字。');
    let selected;
    try { selected = chooseText(ctx, [text], '框选识字'); }
    catch { return finish('confirmation_failed', '未能显示识别结果，未复制。'); }
    if (selected === undefined) return finish('cancelled');
    return write(ctx, selected) ? finish('copied', '已复制所选文字。') :
      finish('write_unconfirmed', '复制结果未知，请检查剪贴板。');
  }
  if (!CLI) return finish('disabled');
  if (!local(CLI, /^raishot-cli\.exe$/i) || !exact(ctx?.input, []) ||
      !['memory', 'file'].includes(CAPTURE_MODE)) return finish('invalid_input');
  const file = CAPTURE_MODE === 'file';
  if (ctx.apiVersion !== 1 || typeof ctx.fs?.stat !== 'function' ||
      (file && (typeof ctx.desktop?.captureRaiShotResult !== 'function' ||
        typeof ctx.desktop?.releaseRaiShotResult !== 'function')) ||
      typeof ctx.process?.capture !== 'function' || typeof ctx.ui?.choose !== 'function' ||
      typeof ctx.clipboard?.writeText !== 'function') {
    return finish('unavailable', '脚本宿主不支持当前识字模式，请检查所需接口。');
  }
  const flag = file ? '--ocr-expected-sha256' : '--capture-ocr-text-json';
  let supported = false;
  try {
    if (ctx.fs.stat(CLI)?.kind === 'file') {
      const p = ctx.process.capture(CLI, ['--help'], {timeoutMs: 2500, allowNonZero: true});
      supported = p?.code === 0 && typeof p.stdout === 'string' && p.stdout.split(/[\s[\]]+/).includes(flag);
    }
  } catch { /* 在用户框选之前检查工具。 */ }
  if (!supported) return finish('cli_unavailable', '请配置支持 ' + flag + ' 的 RaiShot CLI。');
  if (!file) {
    let text;
    try { text = readScreen(ctx); } catch { /* 不转发命令行诊断，也不切换截图路径。 */ }
    return preview(text);
  }
  try {
    shot = ctx.desktop.captureRaiShotResult({timeoutMs: 22000});
  } catch (e) {
    if (e?.effectState === 'not_started') {
      if (e.code === 'capture_session_limit') return finish('session_limit', '截图会话已满，请先检查未释放的截图。');
      return finish('unavailable', '截图未启动，请检查截图工具和文件输出模式是否可用。');
    }
  }
  if (envelope(shot)) {
    if (shot.status === 'cancelled' && shot.errorCode === 'user_cancelled' && shot.image === null &&
        shot.artifactVerified === false && shot.imageEffectState === 'not_started' && shot.warningCode === null) {
      return finish('cancelled');
    }
    if (verified(shot)) {
      let text;
      try {
        text = recognize(ctx, shot.image.path, shot.image.sha256);
      } catch { /* 无法验证的输出一律舍弃。 */ }
      finally { cleanup = release(ctx, shot.requestId); }
      return preview(text);
    }
  }
  return finish('capture_unconfirmed', '未能确认截图结果，未复制或清理文件。');
}
