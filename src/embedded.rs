//! 单次工作进程入口。外层应用先分派 WORKER_ARG，每次会话使用独立的进程与 GPUI 生命周期。
use crate::Result;
use std::sync::atomic::{AtomicBool, Ordering};

pub const WORKER_ARG: &str = "--raishot-worker";
static RECORD_AFTER_SELECTION: AtomicBool = AtomicBool::new(false);

pub(crate) fn take_record_intent() -> bool {
    RECORD_AFTER_SELECTION.swap(false, Ordering::AcqRel)
}

/// 不初始化窗口、托盘或用户配置，供打包时核验工作进程。
pub fn check() -> Result<()> {
    ocr_recipe().map(|_| ())
}

fn ocr_recipe() -> Result<u32> {
    let action = crate::quick_action::builtin_action("ocr-copy").ok_or("缺少文字识别动作")?;
    Ok(action.recipe.pack()?)
}

/// 参数不含程序名和 WORKER_ARG。只接受明确的会话任务，未知参数绝不回退为桌面采集。
pub fn run(args: &[String]) -> Result<()> {
    if args == ["--check"] {
        return check();
    }
    crate::install_worker_diagnostics();
    crate::finish_launch_feedback();
    crate::trace_worker_entry();
    if crate::run_file_launch(args)? {
        return Ok(());
    }
    match args {
        [action] => match action.as_str() {
            "--capture" => crate::run_gpui(false, false, false),
            "--fullscreen" => crate::run_gpui(true, false, false),
            "--all-screens" => crate::run_gpui(false, true, false),
            "--record" => {
                RECORD_AFTER_SELECTION.store(true, Ordering::Release);
                crate::run_gpui(false, false, false)
            }
            "--ocr" => crate::run_gpui_quick(false, false, false, ocr_recipe()?),
            "--history" => crate::run_auxiliary(false, args),
            "--pin-file" | "--pin-restore" => crate::run_pin(action),
            _ => Err("未知截图操作".into()),
        },
        [command, page, name]
            if command == "--settings"
                && page == "--page"
                && matches!(name.as_str(), "pins" | "history" | "settings" | "help") =>
        {
            crate::run_auxiliary(true, args)
        }
        [command, id] if command == "--pin-record" && crate::pin_workspace::valid_pin_id(id) => {
            crate::run_pin_record(id)
        }
        _ => Err("截图参数无效".into()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn record_only_after_one_completed_selection() {
        assert!(!take_record_intent());
        RECORD_AFTER_SELECTION.store(true, Ordering::Release);
        assert!(take_record_intent());
        assert!(!take_record_intent());
    }

    #[test]
    fn region_ocr_uses_builtin_recipe() {
        let recipe = crate::quick_action::QuickRecipe::unpack(ocr_recipe().unwrap())
            .unwrap()
            .unwrap();
        assert_eq!(recipe.source, crate::quick_action::Source::Region);
        assert_eq!(
            recipe.steps_iter().collect::<Vec<_>>(),
            [crate::quick_action::Step::OcrCopy]
        );
    }
}
