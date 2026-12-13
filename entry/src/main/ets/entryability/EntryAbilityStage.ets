// #110 A2 AppStartup AbilityStage
// AppStartup 自动模式下，AbilityStage 创建后自动执行 startup_config.json 中配置的所有非 excludeFromAutoStart 任务
// 任务在 AbilityStage.onCreate 回调之前执行（由系统自动调度）
// 本类只需声明，无需手动调用 startupManager.run()

import { AbilityStage, Configuration, ConfigurationConstant } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { CrashRecoveryUtil } from '../utils/CrashRecoveryUtil';
import { connectTheme } from '../theme/ThemeManager';

const DOMAIN = 0x0000;

export default class EntryAbilityStage extends AbilityStage {
  onCreate(): void {
    // AppStartup 任务已在此回调之前由系统自动执行完成
    // 所有偏好值（colorMode/fontScale/imageLoadType/bduss/isWifi）已写入 AppStorage
    // errorManager 已注册（句柄在 StartupTask_ErrorManager 模块的 errorManagerId 变量）
    hilog.info(DOMAIN, 'EntryAbilityStage', '%{public}s', 'EntryAbilityStage onCreate');

    // 同步初始深浅色模式到 ThemeState，确保自适应文字强调色与当前主题模式一致
    this.syncColorMode(this.context.config?.colorMode);

    // #111 A3 启用应用崩溃恢复（JS Crash 时自动重启）
    // 必须在 AbilityStage.onCreate 调用，早于 UIAbility 创建
    CrashRecoveryUtil.enableRecovery();
  }

  onConfigurationUpdate(newConfig: Configuration): void {
    this.syncColorMode(newConfig.colorMode);
  }

  private syncColorMode(colorMode?: ConfigurationConstant.ColorMode): void {
    if (colorMode === undefined) {
      return;
    }
    const isDark: boolean = colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    try {
      const themeState = connectTheme();
      themeState.setDarkMode(isDark);
    } catch (err) {
      hilog.warn(DOMAIN, 'EntryAbilityStage', 'syncColorMode failed: %{public}s', (err as Error).message);
    }
  }
}
