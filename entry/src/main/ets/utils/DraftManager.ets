// 发帖草稿管理（Phase 4 内容生产）
// 基于 AppStorageManager preferences 持久化，单草稿模型（对齐 Android DraftManager 简化形态）：
// 同一时间只保留最后一篇未发布的帖子草稿，按 JSON 序列化整体存取
// 自动保存策略由调用方（NewThreadPage）控制：输入变化防抖保存 + 页面离开时保存 + 发布成功后清除

import { AppStorageManager } from '../data/AppStorage';
import { StringPrefs } from '../data/PreferenceKeys';
import { Logger } from './Logger';

const TAG: string = 'DraftManager';

const DRAFT_KEY: string = StringPrefs.THREAD_DRAFT.key;

/** 帖子草稿 */
export class ThreadDraft {
  /** 选中的吧 ID（0 = 未选择） */
  forumId: number = 0;
  /** 选中的吧名 */
  forumName: string = '';
  /** 标题 */
  title: string = '';
  /** 正文 */
  content: string = '';
  /** 保存时间戳（毫秒），用于展示"上次编辑"信息 */
  savedAt: number = 0;
}

/**
 * 草稿 JSON 解析纯函数（M32：损坏数据防御规则独立于 preferences，可确定性测试）
 * 规则：空串/结构不完整（title 或 content 非字符串）→ 空草稿；
 * JSON.parse 抛错（损坏 JSON/null）不吞——向上传播给调用方按无草稿处理
 *
 * @param raw 持久化的草稿 JSON 串
 * @returns 解析结果（无有效草稿时 forumId=0 的空草稿）
 */
export function parseDraft(raw: string): ThreadDraft {
  const empty: ThreadDraft = new ThreadDraft();
  if (raw.length === 0) {
    return empty;
  }
  const parsed: ThreadDraft = JSON.parse(raw) as ThreadDraft;
  if (typeof parsed.title !== 'string' || typeof parsed.content !== 'string') {
    // 结构不完整（类型声明不保证运行时结构），按无草稿处理
    return empty;
  }
  return parsed;
}

export class DraftManager {
  /**
   * 保存草稿（整体覆盖式）
   * preferences 写失败不抛出（草稿丢失可接受，不应阻塞发帖主流程）
   */
  static async save(draft: ThreadDraft): Promise<void> {
    try {
      draft.savedAt = Date.now();
      await AppStorageManager.getInstance().setString(DRAFT_KEY, JSON.stringify(draft));
    } catch (err) {
      Logger.warn(TAG, `[DraftManager] save failed: ${(err as Error).message}`);
    }
  }

  /**
   * 读取草稿
   * @returns 草稿（forumId=0 表示无有效草稿）；损坏 JSON 返回空草稿
   */
  static async load(): Promise<ThreadDraft> {
    const empty: ThreadDraft = new ThreadDraft();
    try {
      const raw: string = await AppStorageManager.getInstance().getString(DRAFT_KEY, '');
      // M32：解析/防御规则提取为 parseDraft 纯函数（JSON.parse 抛错由此处 catch 记日志）
      return parseDraft(raw);
    } catch (err) {
      Logger.warn(TAG, `[DraftManager] load failed: ${(err as Error).message}`);
      return empty;
    }
  }

  /** 清除草稿（发布成功后调用） */
  static async clear(): Promise<void> {
    try {
      await AppStorageManager.getInstance().remove(DRAFT_KEY);
    } catch (err) {
      Logger.warn(TAG, `[DraftManager] clear failed: ${(err as Error).message}`);
    }
  }
}

// ============================================================================
// 评论回复草稿缓存（按回复目标 tid:postId:subPostId 索引，LRU 上限 30 条）
// 解决用户关闭 ReplyBox 回看原帖或误滑关闭半模态时已输入内容丢失的 UX 痛点
// ============================================================================

const REPLY_DRAFT_MAX_ENTRIES: number = 30;
const replyDraftCache: Map<string, string> = new Map<string, string>();

/** 构造评论回复草稿唯一键 */
export function buildReplyDraftKey(tid: number, postId: number = 0, subPostId: number = 0): string {
  return `${tid}:${postId}:${subPostId}`;
}

/** 保存评论回复草稿（纯空白内容视为清空） */
export function saveReplyDraft(tid: number, postId: number, subPostId: number, content: string): void {
  if (tid <= 0) {
    return;
  }
  const key: string = buildReplyDraftKey(tid, postId, subPostId);
  if (content.trim().length === 0) {
    replyDraftCache.delete(key);
    return;
  }
  if (replyDraftCache.has(key)) {
    replyDraftCache.delete(key);
  } else if (replyDraftCache.size >= REPLY_DRAFT_MAX_ENTRIES) {
    const oldestKey: string | undefined = replyDraftCache.keys().next().value;
    if (oldestKey !== undefined) {
      replyDraftCache.delete(oldestKey);
    }
  }
  replyDraftCache.set(key, content);
}

/** 读取评论回复草稿（命中时刷新 LRU 顺序） */
export function loadReplyDraft(tid: number, postId: number, subPostId: number): string {
  if (tid <= 0) {
    return '';
  }
  const key: string = buildReplyDraftKey(tid, postId, subPostId);
  const saved: string | undefined = replyDraftCache.get(key);
  if (saved === undefined) {
    return '';
  }
  replyDraftCache.delete(key);
  replyDraftCache.set(key, saved);
  return saved;
}

/** 清除指定回复目标的草稿（发送成功后调用） */
export function clearReplyDraft(tid: number, postId: number, subPostId: number): void {
  if (tid <= 0) {
    return;
  }
  replyDraftCache.delete(buildReplyDraftKey(tid, postId, subPostId));
}

/** 清空全部回复草稿（登出或测试重置时调用） */
export function clearAllReplyDrafts(): void {
  replyDraftCache.clear();
}
