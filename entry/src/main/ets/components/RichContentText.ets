// 评论区共享富文本与徽章组件（单一事实源）
// 收敛 ThreadPage(FirstPostHeader/PostItem)、SubPostsPage(SubPostItemView)、
// ThreadCard(HotPostPreview)、ReplyBox(OriginalPostPreview) 5 处重复富文本渲染逻辑，
// 统一接入：安全表情 URL（EmoticonManager）、文本净化（sanitizeCommentText）、
// 高对比度强调色（themeState.accentText）与安全链接回调。

import { ContentFragment, ContentFragmentType, SubPostInfo } from '../model/ForumModels';
import { ThemeState } from '../theme/ThemeManager';
import { EmoticonManager } from '../utils/EmoticonManager';
import { sanitizeCommentText, resolveAuthorDisplayName } from '../utils/CommentRenderUtil';
import { RADIUS_PILL } from '../theme/DesignTokens';

/**
 * 评论区通用富文本组件（支持 TEXT / LINK / AT / EMOJI，跳过 VIDEO 块）
 */
@ComponentV2
export struct RichContentText {
  @Param fragments: ContentFragment[] = [];
  @Param fallbackText: string = '';
  @Require @Param themeState: ThemeState;
  @Param fontSize: number = 15;
  @Param lineHeight: number = 24;
  @Param textColor: ResourceColor = $r('app.color.text_primary');
  @Param emojiSize: number = 20;
  /** 最大行数（0 表示不限制） */
  @Param maxLines: number = 0;
  /** 是否允许点击链接和 @用户（原帖预览卡场景可置 false） */
  @Param enableInteraction: boolean = true;
  @Event onAtClick?: (uid: number, name: string) => void;
  @Event onLinkClick?: (link: string) => void;

  build() {
    if (this.fragments.length > 0) {
      Text() {
        ForEach(this.fragments, (frag: ContentFragment, idx: number) => {
          if (frag.type === ContentFragmentType.LINK) {
            Span(sanitizeCommentText(frag.text.length > 0 ? frag.text : frag.link))
              .fontColor(this.themeState.accentText)
              .decoration({
                type: TextDecorationType.Underline,
                color: this.themeState.accentText
              })
              .onClick(() => {
                if (this.enableInteraction && this.onLinkClick) {
                  this.onLinkClick(frag.link.length > 0 ? frag.link : frag.text);
                }
              })
          } else if (frag.type === ContentFragmentType.AT) {
            Span(sanitizeCommentText(frag.text))
              .fontColor(this.themeState.accentText)
              .fontWeight(FontWeight.Medium)
              .onClick(() => {
                if (this.enableInteraction && this.onAtClick && frag.uid > 0) {
                  this.onAtClick(frag.uid, frag.text);
                }
              })
          } else if (frag.type === ContentFragmentType.EMOJI) {
            if (EmoticonManager.isSafeEmoticonId(frag.text)) {
              ImageSpan(EmoticonManager.getEmoticonUrl(frag.text))
                .width(this.emojiSize)
                .height(this.emojiSize)
                .verticalAlign(ImageSpanAlignment.CENTER)
            } else if (frag.emojiDesc.length > 0) {
              Span(`[${sanitizeCommentText(frag.emojiDesc)}]`)
                .fontColor($r('app.color.text_secondary'))
            } else {
              Span('')
            }
          } else if (frag.type === ContentFragmentType.VIDEO) {
            // 视频碎片由独立块级组件 VideoCoverPlaceholder 渲染
            Span('')
          } else {
            Span(sanitizeCommentText(frag.text))
          }
        }, (frag: ContentFragment, idx: number) => `${idx}_${frag.type}_${frag.text}`)
      }
      .fontSize(this.fontSize)
      .fontColor(this.textColor)
      .lineHeight(this.lineHeight)
      .width('100%')
      .maxLines(this.maxLines > 0 ? this.maxLines : undefined)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
    } else if (this.fallbackText.length > 0) {
      Text(sanitizeCommentText(this.fallbackText))
        .fontSize(this.fontSize)
        .fontColor(this.textColor)
        .lineHeight(this.lineHeight)
        .width('100%')
        .maxLines(this.maxLines > 0 ? this.maxLines : undefined)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
  }
}

/**
 * 楼中楼单条紧凑预览行（供 PostItem 楼中楼预览与 ThreadCard 吧内热评预览共用）
 * 特点：
 * - 作者名使用经 WCAG AA 校准的 accentText + Medium 字重
 * - 若回复者为楼主，行内显示柔和「[楼主]」标识
 * - 正文使用 comment_text 专用语义色（亮 #2C313A / 暗 #D5D9E2），清晰护眼且与主帖形成层次
 * - 支持内联表情 ImageSpan、@提及与链接高亮
 */
@ComponentV2
export struct SubPostPreviewLine {
  @Require @Param subPost: SubPostInfo;
  @Require @Param themeState: ThemeState;
  @Param isThreadAuthor: boolean = false;
  @Param maxLines: number = 3;
  @Event onLineClick?: () => void;

  @Computed
  get authorDisplayName(): string {
    return resolveAuthorDisplayName(this.subPost.author);
  }

  build() {
    Text() {
      Span(this.authorDisplayName)
        .fontColor(this.themeState.accentText)
        .fontWeight(FontWeight.Medium)

      if (this.isThreadAuthor) {
        Span(' ')
        Span($r('app.string.author_label'))
          .fontSize(11)
          .fontColor(this.themeState.accentText)
          .fontWeight(FontWeight.Medium)
      }

      if (this.subPost.fragments.length > 0) {
        Span('：')
          .fontColor($r('app.color.comment_text'))
        ForEach(this.subPost.fragments, (frag: ContentFragment, idx: number) => {
          if (frag.type === ContentFragmentType.AT) {
            Span(sanitizeCommentText(frag.text))
              .fontColor(this.themeState.accentText)
          } else if (frag.type === ContentFragmentType.LINK) {
            Span(sanitizeCommentText(frag.text.length > 0 ? frag.text : frag.link))
              .fontColor(this.themeState.accentText)
          } else if (frag.type === ContentFragmentType.EMOJI) {
            if (EmoticonManager.isSafeEmoticonId(frag.text)) {
              ImageSpan(EmoticonManager.getEmoticonUrl(frag.text))
                .width(16)
                .height(16)
                .verticalAlign(ImageSpanAlignment.CENTER)
            } else {
              Span('')
            }
          } else if (frag.type === ContentFragmentType.VIDEO) {
            Span('')
          } else {
            Span(sanitizeCommentText(frag.text))
              .fontColor($r('app.color.comment_text'))
          }
        }, (frag: ContentFragment, idx: number) => `sp_frag_${idx}_${frag.type}_${frag.text}`)
      } else if (this.subPost.content.length > 0) {
        Span('：' + sanitizeCommentText(this.subPost.content))
          .fontColor($r('app.color.comment_text'))
      }
    }
    .fontSize(13.5)
    .lineHeight(20)
    .fontColor($r('app.color.comment_text'))
    .maxLines(this.maxLines)
    .textOverflow({ overflow: TextOverflow.Ellipsis })
    .width('100%')
    .hitTestBehavior(HitTestMode.Transparent)
    .onClick(() => {
      if (this.onLineClick) {
        this.onLineClick();
      }
    })
  }
}

/**
 * 评论区作者身份胶囊组（楼主 / 吧务 / 吧等级 Lv.X / 热评）
 * 统一视觉语言：小胶囊圆角 + 高对比度语义色，自动适配亮/暗模式与自定义主题色
 */
@ComponentV2
export struct AuthorBadgesRow {
  @Param isAuthor: boolean = false;
  @Param isBawu: boolean = false;
  @Param level: number = 0;
  @Param isHot: boolean = false;
  @Require @Param themeState: ThemeState;

  build() {
    Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center }) {
      if (this.isAuthor) {
        Text($r('app.string.author_label'))
          .fontSize(10)
          .maxLines(1)
          .flexShrink(0)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.themeState.accentText)
          .padding({ left: 6, right: 6, top: 1.5, bottom: 1.5 })
          .backgroundColor(this.themeState.badgeBg)
          .borderRadius(RADIUS_PILL)
          .margin({ right: 5, top: 1, bottom: 1 })
      }

      if (this.isBawu) {
        Text($r('app.string.bawu_label'))
          .fontSize(10)
          .maxLines(1)
          .flexShrink(0)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.badge_bawu_text'))
          .padding({ left: 6, right: 6, top: 1.5, bottom: 1.5 })
          .backgroundColor($r('app.color.badge_bawu_bg'))
          .borderRadius(RADIUS_PILL)
          .margin({ right: 5, top: 1, bottom: 1 })
      }

      if (this.level > 0) {
        Text(`Lv.${this.level}`)
          .fontSize(10)
          .maxLines(1)
          .flexShrink(0)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.badge_level_text'))
          .padding({ left: 5, right: 5, top: 1.5, bottom: 1.5 })
          .backgroundColor($r('app.color.badge_level_bg'))
          .borderRadius(RADIUS_PILL)
          .margin({ right: 5, top: 1, bottom: 1 })
      }

      if (this.isHot) {
        Text($r('app.string.hot_comment_label'))
          .fontSize(10)
          .maxLines(1)
          .flexShrink(0)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.badge_hot_text'))
          .padding({ left: 6, right: 6, top: 1.5, bottom: 1.5 })
          .backgroundColor($r('app.color.badge_hot_bg'))
          .borderRadius(RADIUS_PILL)
          .margin({ right: 5, top: 1, bottom: 1 })
      }
    }
  }
}
