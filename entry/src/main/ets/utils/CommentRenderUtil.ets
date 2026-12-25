// 评论区渲染与交互纯函数工具
// 统一处理：文本安全净化（防 BiDi 欺骗与换行刷屏 DoS）、作者显示名回退、
// 1-based 楼层号规范化、长评论自动折叠阈值、热评判定、楼中楼预览排序截取。

import { UserInfo, SubPostInfo, ContentFragment, ContentFragmentType } from '../model/ForumModels';

/** 匿名用户兜底文案 */
export const DEFAULT_ANONYMOUS_NAME: string = '匿名';
/** 楼中楼预览默认最大条数 */
export const DEFAULT_SUB_POST_PREVIEW_MAX: number = 3;
/** 长评论折叠字符数阈值 */
export const LONG_COMMENT_CHAR_THRESHOLD: number = 260;
/** 长评论折叠换行数阈值 */
export const LONG_COMMENT_NEWLINE_THRESHOLD: number = 7;
/** 热评（神评）判定最低赞数阈值 */
export const HOT_COMMENT_MIN_AGREE: number = 10;

// 危险双向文字覆盖/隔离控制字符（Trojan Source / BiDi 视觉欺骗）与不可见空字节
const BIDI_AND_CONTROL_PATTERN: RegExp = /[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F\u202A-\u202E\u2066-\u2069]/g;
// 恶意多行刷屏压缩：连续 4 个及以上换行压缩为最多 2 个空行（3 个 \n）
const EXCESSIVE_NEWLINES_PATTERN: RegExp = /\n{4,}/g;

/**
 * 净化评论文本：
 * - 去除 NUL/控制字符与 BiDi 方向覆盖字符，防文字倒置欺骗
 * - 统一 CRLF/CR 为 LF，压缩 4+ 连续空行防止刷屏撑爆列表高度与渲染卡顿
 */
export function sanitizeCommentText(raw: string): string {
  if (!raw || raw.length === 0) {
    return '';
  }
  const normalized: string = raw.replace(/\r\n/g, '\n').replace(/\r/g, '\n');
  const stripped: string = normalized.replace(BIDI_AND_CONTROL_PATTERN, '');
  return stripped.replace(EXCESSIVE_NEWLINES_PATTERN, '\n\n\n');
}

/**
 * 统一解析评论作者显示名：
 * 优先使用 nickname（百度贴吧 name_show），其次使用 name，均为空时回退匿名
 */
export function resolveAuthorDisplayName(
  author: UserInfo | undefined,
  fallback: string = DEFAULT_ANONYMOUS_NAME
): string {
  if (author === undefined) {
    return fallback;
  }
  const nick: string = author.nickname ? author.nickname.trim() : '';
  if (nick.length > 0) {
    return sanitizeCommentText(nick);
  }
  const name: string = author.name ? author.name.trim() : '';
  if (name.length > 0) {
    return sanitizeCommentText(name);
  }
  return fallback;
}

/**
 * 规范化贴吧 1-based 楼层号（修正此前多处误用 floor + 1 的 off-by-one 问题）
 * 有效值返回原正整数，无效值（<=0/NaN）返回 0
 */
export function normalizeFloorNumber(floor: number): number {
  if (!Number.isFinite(floor) || floor <= 0) {
    return 0;
  }
  return Math.floor(floor);
}

/**
 * 判断一条评论正文是否属于长评论（超过字数或换行阈值，默认折叠显示「展开全文」）
 */
export function shouldCollapseLongComment(content: string): boolean {
  if (!content || content.length === 0) {
    return false;
  }
  const clean: string = sanitizeCommentText(content);
  if (clean.length > LONG_COMMENT_CHAR_THRESHOLD) {
    return true;
  }
  let newlineCount: number = 0;
  for (let i: number = 0; i < clean.length; i++) {
    if (clean.charCodeAt(i) === 10) {
      newlineCount++;
      if (newlineCount >= LONG_COMMENT_NEWLINE_THRESHOLD) {
        return true;
      }
    }
  }
  return false;
}

/**
 * 判断一条评论是否满足「热评」微标条件
 * 条件：赞数 >= 10 且明显高于踩数（agreeNum > disagreeNum * 2）
 */
export function isHotComment(agreeNum: number, disagreeNum: number): boolean {
  if (!Number.isFinite(agreeNum) || agreeNum < HOT_COMMENT_MIN_AGREE) {
    return false;
  }
  const safeDisagree: number = Number.isFinite(disagreeNum) && disagreeNum > 0 ? disagreeNum : 0;
  return agreeNum > safeDisagree * 2;
}

/**
 * 对楼中楼预览列表按时间正序排序并截取前 maxCount 条
 * 供 PostItem 通过 @Computed 缓存调用，消除单次 build() 重复分配与排序
 */
export function sortSubPostPreviews(
  subPostList: SubPostInfo[],
  maxCount: number = DEFAULT_SUB_POST_PREVIEW_MAX
): SubPostInfo[] {
  if (!subPostList || subPostList.length === 0 || maxCount <= 0) {
    return [];
  }
  const copy: SubPostInfo[] = subPostList.slice();
  copy.sort((first: SubPostInfo, second: SubPostInfo): number => {
    if (first.createTime !== second.createTime) {
      return first.createTime - second.createTime;
    }
    return first.spid - second.spid;
  });
  return copy.slice(0, maxCount);
}

/**
 * 从富文本碎片中提取有效视频碎片（供 PostItem / FirstPostHeader 缓存使用）
 */
export function extractVideoFragments(fragments: ContentFragment[]): ContentFragment[] {
  if (!fragments || fragments.length === 0) {
    return [];
  }
  const videos: ContentFragment[] = [];
  for (let i: number = 0; i < fragments.length; i++) {
    const frag: ContentFragment = fragments[i];
    if (frag.type === ContentFragmentType.VIDEO && frag.videoUrl.length > 0) {
      videos.push(frag);
    }
  }
  return videos;
}

/**
 * 从楼层或楼中楼提取用于复制/折叠摘要的纯文本
 */
export function extractCopyableCommentText(fragments: ContentFragment[], fallbackContent: string): string {
  if (fragments && fragments.length > 0) {
    const parts: string[] = [];
    for (let i: number = 0; i < fragments.length; i++) {
      const frag: ContentFragment = fragments[i];
      if (frag.type === ContentFragmentType.TEXT || frag.type === ContentFragmentType.AT) {
        parts.push(frag.text);
      } else if (frag.type === ContentFragmentType.LINK) {
        parts.push(frag.link.length > 0 ? frag.link : frag.text);
      } else if (frag.type === ContentFragmentType.EMOJI) {
        parts.push(frag.emojiDesc.length > 0 ? `[${frag.emojiDesc}]` : '');
      }
    }
    const joined: string = sanitizeCommentText(parts.join('')).trim();
    if (joined.length > 0) {
      return joined;
    }
  }
  return sanitizeCommentText(fallbackContent).trim();
}

/**
 * 格式化贴吧显示名（用于帖子页顶栏：若未以“吧”结尾则自动补“吧”）
 */
export function formatForumDisplayName(forumName: string): string {
  const trimmed: string = sanitizeCommentText(forumName).trim();
  if (trimmed.length === 0) {
    return '';
  }
  return trimmed.endsWith('吧') ? trimmed : `${trimmed}吧`;
}

/** 光标位置插入文本的结果 */
export class TextInsertResult {
  content: string = '';
  caret: number = 0;

  constructor(content: string = '', caret: number = 0) {
    this.content = content;
    this.caret = caret;
  }
}

/**
 * 在当前选区/光标位置插入文本片段（表情、@提及等），并严格遵守最大长度上限
 */
export function insertTextAtCursor(
  content: string,
  snippet: string,
  selectionStart: number,
  selectionEnd: number,
  maxLength: number
): TextInsertResult {
  const len: number = content.length;
  const rawStart: number = Number.isFinite(selectionStart) ? Math.floor(selectionStart) : len;
  const rawEnd: number = Number.isFinite(selectionEnd) ? Math.floor(selectionEnd) : rawStart;
  let start: number = Math.max(0, Math.min(len, rawStart));
  let end: number = Math.max(0, Math.min(len, rawEnd));
  if (start > end) {
    const tmp: number = start;
    start = end;
    end = tmp;
  }
  const before: string = content.slice(0, start);
  const after: string = content.slice(end);
  const safeMax: number = maxLength > 0 ? maxLength : Number.MAX_SAFE_INTEGER;
  const remaining: number = safeMax - before.length - after.length;
  if (remaining <= 0 || snippet.length === 0) {
    return new TextInsertResult(content, end);
  }
  const clippedSnippet: string = snippet.length > remaining ? snippet.slice(0, remaining) : snippet;
  const nextContent: string = `${before}${clippedSnippet}${after}`;
  return new TextInsertResult(nextContent, before.length + clippedSnippet.length);
}

/** 快捷 @ 提及候选项 */
export class MentionCandidate {
  uid: number = 0;
  displayName: string = '';
  isOp: boolean = false;

  constructor(uid: number = 0, displayName: string = '', isOp: boolean = false) {
    this.uid = uid;
    this.displayName = displayName;
    this.isOp = isOp;
  }
}

/**
 * 构建快捷 @ 候选人列表：楼主优先置顶，按显示名去重，过滤空名/匿名，限制上限避免横向栏过长
 */
export function buildMentionCandidates(
  threadAuthor: UserInfo | undefined,
  authors: UserInfo[],
  maxCount: number = 12
): MentionCandidate[] {
  if (maxCount <= 0) {
    return [];
  }
  const result: MentionCandidate[] = [];
  const seenNames: Set<string> = new Set<string>();
  const opUid: number = threadAuthor !== undefined ? threadAuthor.uid : 0;

  if (threadAuthor !== undefined) {
    const opName: string = resolveAuthorDisplayName(threadAuthor, '');
    if (opName.length > 0 && opName !== DEFAULT_ANONYMOUS_NAME) {
      seenNames.add(opName);
      result.push(new MentionCandidate(threadAuthor.uid, opName, true));
    }
  }

  for (let i: number = 0; i < authors.length && result.length < maxCount; i++) {
    const user: UserInfo = authors[i];
    const displayName: string = resolveAuthorDisplayName(user, '');
    if (displayName.length === 0 || displayName === DEFAULT_ANONYMOUS_NAME) {
      continue;
    }
    if (seenNames.has(displayName)) {
      continue;
    }
    seenNames.add(displayName);
    const isOp: boolean = opUid > 0 && user.uid === opUid;
    result.push(new MentionCandidate(user.uid, displayName, isOp));
  }
  return result;
}
