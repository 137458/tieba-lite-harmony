// 评论区安全链接校验与交互处理工具
// 防御策略：
//   1. 严格协议白名单（仅允许 http:// 与 https://），拒绝 javascript:/file:/data:/intent: 等危险 scheme
//   2. 拒绝控制字符、空白字符、空 host 或过长畸形 URL
//   3. 识别贴吧站内帖子链接（tieba.baidu.com/p/{tid}），直接站内跳转无需拉起外部浏览器
//   4. 外部链接弹出带目标域名（hostname）的安全确认弹窗，防钓鱼并支持「打开 / 复制 / 取消」

import { common, Want } from '@kit.AbilityKit';
import { promptAction, UIContext } from '@kit.ArkUI';
import { BusinessError, pasteboard } from '@kit.BasicServicesKit';
import { getResourceString } from './ResourceUtil';
import { Logger } from './Logger';

const TAG: string = 'SafeLinkUtil';
const MAX_URL_LENGTH: number = 2048;
const SAFE_HTTP_URL_PATTERN: RegExp = /^https?:\/\/([a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)*(?::\d{1,5})?)(?:[\/?#][^\s\u0000-\u001F\u007F]*)?$/;
const TIEBA_THREAD_URL_PATTERN: RegExp = /^https?:\/\/(?:tieba|tiebac|wapp)\.baidu\.com\/p\/(\d+)(?:[\/?#].*)?$/i;

/** 链接安全解析结果 */
export class SafeLinkInfo {
  readonly isValid: boolean;
  readonly normalizedUrl: string;
  readonly host: string;
  readonly internalThreadId: number;
  readonly seeLz: boolean;

  constructor(
    isValid: boolean,
    normalizedUrl: string = '',
    host: string = '',
    internalThreadId: number = 0,
    seeLz: boolean = false
  ) {
    this.isValid = isValid;
    this.normalizedUrl = normalizedUrl;
    this.host = host;
    this.internalThreadId = internalThreadId;
    this.seeLz = seeLz;
  }
}

/**
 * 纯函数校验并解析评论区链接（无系统 UI 依赖，便于单元测试）
 */
export function inspectSafeLink(rawUrl: string): SafeLinkInfo {
  if (!rawUrl || rawUrl.length === 0) {
    return new SafeLinkInfo(false);
  }
  const trimmed: string = rawUrl.trim();
  if (trimmed.length === 0 || trimmed.length > MAX_URL_LENGTH) {
    return new SafeLinkInfo(false);
  }
  // 拒绝内嵌换行、控制字符或含凭证的用户信息段（防 @ 钓鱼伪装域名）
  if (/[\s\u0000-\u001F\u007F]/.test(trimmed)) {
    return new SafeLinkInfo(false);
  }
  const match: RegExpExecArray | null = SAFE_HTTP_URL_PATTERN.exec(trimmed);
  if (match === null) {
    return new SafeLinkInfo(false);
  }
  const hostWithPort: string = match[1];
  const colonIdx: number = hostWithPort.indexOf(':');
  const host: string = (colonIdx >= 0 ? hostWithPort.substring(0, colonIdx) : hostWithPort).toLowerCase();
  if (host.length === 0 || host.startsWith('.') || host.endsWith('.')) {
    return new SafeLinkInfo(false);
  }
  if (colonIdx >= 0) {
    const port: number = Number(hostWithPort.substring(colonIdx + 1));
    if (Number.isNaN(port) || port < 1 || port > 65535) {
      return new SafeLinkInfo(false);
    }
  }

  // 识别贴吧站内帖子链接（https://tieba.baidu.com/p/{tid}[?see_lz=1]）
  const threadMatch: RegExpExecArray | null = TIEBA_THREAD_URL_PATTERN.exec(trimmed);
  if (threadMatch !== null) {
    const tid: number = Number(threadMatch[1]);
    if (!Number.isNaN(tid) && tid > 0 && Number.isSafeInteger(tid)) {
      const seeLz: boolean = /[?&]see_lz=(?:1|true)(?:&|$)/i.test(trimmed);
      return new SafeLinkInfo(true, trimmed, host, tid, seeLz);
    }
  }

  return new SafeLinkInfo(true, trimmed, host, 0, false);
}

/**
 * 校验链接是否为安全的 http/https URL
 */
export function isSafeHttpUrl(rawUrl: string): boolean {
  return inspectSafeLink(rawUrl).isValid;
}

/**
 * 复制文本至系统剪贴板
 */
export async function copyTextToClipboard(text: string): Promise<boolean> {
  if (text.length === 0) {
    return false;
  }
  try {
    const pasteData: pasteboard.PasteData = pasteboard.createData(
      pasteboard.MIMETYPE_TEXT_PLAIN,
      text
    );
    await pasteboard.getSystemPasteboard().setData(pasteData);
    return true;
  } catch (err) {
    Logger.warn(TAG, `[SafeLinkUtil] copyTextToClipboard failed: ${(err as BusinessError).message}`);
    return false;
  }
}

/**
 * 安全打开外部浏览器（仅允许经 inspectSafeLink 校验的 http/https URL）
 */
function openExternalBrowser(
  normalizedUrl: string,
  uiContext: UIContext,
  showToast: (msg: string) => void
): void {
  try {
    const hostContext: common.UIAbilityContext | undefined =
      uiContext.getHostContext() as common.UIAbilityContext;
    if (hostContext === null || hostContext === undefined) {
      showToast(getResourceString($r('app.string.about_open_failed')));
      return;
    }
    const want: Want = {
      action: 'ohos.want.action.viewData',
      entities: ['entity.system.browsable'],
      uri: normalizedUrl
    };
    hostContext.startAbility(want).catch((err: BusinessError) => {
      Logger.warn(TAG, `[SafeLinkUtil] startAbility failed: code=${err.code}`);
      if (err.code === 16000019) {
        showToast(getResourceString($r('app.string.about_no_browser')));
      } else {
        showToast(getResourceString($r('app.string.about_open_failed')));
      }
    });
  } catch (err) {
    Logger.warn(TAG, `[SafeLinkUtil] openExternalBrowser exception: ${(err as Error).message}`);
    showToast(getResourceString($r('app.string.about_open_failed')));
  }
}

/**
 * 评论区点击超链接统一入口：
 * - 非法/危险协议直接拦截并提示
 * - 贴吧站内帖子链接直接站内跳转
 * - 外部链接弹出带目标域名的安全确认对话框（打开 / 复制 / 取消）
 */
export function handleSafeLinkClick(
  rawUrl: string,
  uiContext: UIContext,
  onOpenInternalThread?: (tid: number, seeLz: boolean) => void
): void {
  const showToast = (msg: string): void => {
    try {
      uiContext.getPromptAction().showToast({ message: msg });
    } catch (err) {
      Logger.warn(TAG, `[SafeLinkUtil] showToast failed: ${(err as Error).message}`);
    }
  };

  const info: SafeLinkInfo = inspectSafeLink(rawUrl);
  if (!info.isValid) {
    Logger.warn(TAG, '[SafeLinkUtil] blocked unsafe or invalid link');
    showToast(getResourceString($r('app.string.link_unsafe_blocked')));
    return;
  }

  // 贴吧站内帖子链接优先站内打开
  if (info.internalThreadId > 0 && onOpenInternalThread !== undefined) {
    onOpenInternalThread(info.internalThreadId, info.seeLz);
    return;
  }

  // 外链二次确认（明示目标域名防钓鱼）
  try {
    uiContext.getPromptAction().showDialog({
      title: getResourceString($r('app.string.link_open_confirm_title')),
      message: getResourceString($r('app.string.link_open_confirm_message', info.host, info.normalizedUrl)),
      buttons: [
        { text: getResourceString($r('app.string.link_action_open')), color: $r('app.color.primary') },
        { text: getResourceString($r('app.string.link_action_copy')), color: $r('app.color.text_primary') },
        { text: getResourceString($r('app.string.cancel_button')), color: $r('app.color.text_secondary') }
      ]
    }).then((res: promptAction.ShowDialogSuccessResponse) => {
      if (res.index === 0) {
        openExternalBrowser(info.normalizedUrl, uiContext, showToast);
      } else if (res.index === 1) {
        copyTextToClipboard(info.normalizedUrl).then((ok: boolean) => {
          showToast(getResourceString(ok ? $r('app.string.copied_to_clipboard') : $r('app.string.copy_failed')));
        });
      }
    }).catch((err: Error) => {
      Logger.warn(TAG, `[SafeLinkUtil] showDialog failed: ${err.message}`);
    });
  } catch (err) {
    Logger.warn(TAG, `[SafeLinkUtil] showDialog exception: ${(err as Error).message}`);
  }
}
