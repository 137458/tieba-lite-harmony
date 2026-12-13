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
