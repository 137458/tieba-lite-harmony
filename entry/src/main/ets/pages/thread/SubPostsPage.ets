import { HdsNavDestination, ScrollEffectType } from '@kit.UIDesignKit';
import { inputMethod } from '@kit.IMEKit';
import { TiebaAPI } from '../../api/TiebaAPI';
import { SubPostInfo, PostInfo } from '../../model/ForumModels';
import { ImageLoadTypeState, IsWifiState, MaterialLevelState, SafeBottomState, connectImageLoadType, connectIsWifi, connectMaterialLevel, connectSafeBottom } from '../../model/AppStorageV2Models';
import { MATERIAL_TYPE_IMMERSIVE, resolveMaterialLevel, resolveReplySheetMaterial } from '../../theme/MaterialUtil';
import { LoadingView } from '../../components/LoadingView';
import { ErrorView } from '../../components/ErrorView';
import { ReplyBox, ReplyTarget } from '../../components/ReplyBox';
import { RichContentText, AuthorBadgesRow } from '../../components/RichContentText';
import { getResourceString } from '../../utils/ResourceUtil';
import { formatRelativeTime } from '../../utils/TimeUtil';
import { formatCount } from '../../utils/FormatUtil';
import { CommonDataSource } from '../../utils/CommonDataSource';
import { getAvatarImageUrl } from '../../utils/ImageLoadUtil';
import { connectTheme, ThemeState } from '../../theme/ThemeManager';
import { RADIUS_CARD, RADIUS_PILL, BORDER_HAIRLINE } from '../../theme/DesignTokens';
import { VibratorUtil } from '../../utils/VibratorUtil';
import { RouterUtil, SubPostsNavParams, UserProfileNavParams, ThreadNavParams } from '../../utils/RouterUtil';
import { getStatusBarHeight } from '../../utils/StatusBarUtil';
import {
  resolveAuthorDisplayName,
  normalizeFloorNumber,
  isHotComment,
  extractCopyableCommentText
} from '../../utils/CommentRenderUtil';
import { handleSafeLinkClick, copyTextToClipboard } from '../../utils/SafeLinkUtil';
import { Logger } from '../../utils/Logger';

const TAG: string = 'SubPostsPage';

// 楼中楼卡片上下边距（vp）
const SUB_POST_ITEM_VERTICAL_MARGIN: number = 4;
// 列表底部加载更多/已加载全部项的高度（vp）
const LOAD_MORE_ITEM_HEIGHT: number = 48;
// LazyForEach 缓存数量（前后各缓存 N 项，提升滚动流畅度）
const LIST_CACHED_COUNT: number = 5;
// HdsNavDestination titleBar mini 模式高度（vp）
const TITLE_BAR_HEIGHT: number = 48;
// 回帖成功后滚动定位的延迟（ms），等待数据源变化后列表完成布局
const REPLY_LOCATE_SCROLL_DELAY_MS: number = 100;

/**
 * #73 楼中楼列表页
 *
 * 路由参数（router.pushUrl params）：
 *   - tid:    number  必需，主题帖 id
 *   - pid:    number  必需，楼层 id（要查询楼中楼的楼层）
 *   - floor:  number  可选，楼层号（用于标题显示，从 0 开始）
 *
 * 实现：
 *   - 调用 TiebaAPI.getComments(tid, pid, pn) 获取楼中楼列表
 *   - 分页：onReachEnd 触发 loadMore，pn 递增
 *   - 点赞：复用 TiebaAPI.agree(tid, spid, true)（isComment=true 走 obj_type=2 楼中楼）
 *   - 富文本渲染复用 PostItem 的 Text+Span+ImageSpan 模式（#71）
 */
/**
 * 单条楼中楼卡片（独立 @ComponentV2 + @Require @Param）
 * 用 @Require @Param 响应 SubPostInfo（@ObservedV2 + @Trace）的字段变化，
 * 点赞时 isAgreed/agreeNum 变化会自动局部刷新，无需 slice() 触发重建
 * A11 GlobalReuse：加 @ReusableV2，楼中楼列表滚动时复用减少创建/销毁开销（无 @Local 字段，无需 aboutToReuse）
 */
@ReusableV2
@ComponentV2
struct SubPostItemView {
  @Require @Param post: SubPostInfo;
  // 性能优化：themeState 由父组件传入，避免每个复用卡片独立 connectTheme()
  @Require @Param themeState: ThemeState;
  /** 是否为主题帖楼主发言 */
  @Param isThreadAuthor: boolean = false;
  /** 点赞回调（父组件传入，乐观更新 + 失败回滚） */
  @Event onAgreeClick?: (post: SubPostInfo) => void;
  /** 回复按钮回调（打开 ReplyBox） */
  @Event onReplyClick?: (post: SubPostInfo) => void;
  /** 点击作者头像/名字回调（跳转用户主页） */
  @Event onAuthorClick?: (portrait: string, name: string, uid: number) => void;
  /** 点击 @用户 回调（跳转被@用户主页，仅 uid + 昵称） */
  @Event onAtClick?: (uid: number, name: string) => void;
  /** 点击评论区链接回调（走 SafeLinkUtil 协议白名单与域名确认） */
  @Event onLinkClick?: (link: string) => void;
  // #79 图片加载策略：由父组件从 AppStorageV2 传入
  @Param imageLoadType: number = 0;
  @Param isWifi: boolean = false;
  /** 点赞弹跳动效计数器 */
  @Local agreeTrigger: number = 0;

  @Computed
  get displayAuthorName(): string {
    return resolveAuthorDisplayName(this.post.author);
  }

  @Computed
  get isHot(): boolean {
    return isHotComment(this.post.agreeNum, 0);
  }

  aboutToReuse(params: Object): void {
    this.agreeTrigger = 0;
  }

  // Toast 提示 helper（API 12+ 推荐用 UIContext.getPromptAction() 替代全局 promptAction）
  private showToast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message });
    } catch (err) {
      Logger.warn(TAG, `[SubPostItemView] showToast failed: ${(err as Error).message}`);
    }
  }

  private copySubPostText(): void {
    const text: string = extractCopyableCommentText(this.post.fragments, this.post.content);
    if (text.length === 0) {
      this.showToast(getResourceString($r('app.string.copy_failed')));
      return;
    }
    copyTextToClipboard(text).then((ok: boolean) => {
      this.showToast(getResourceString(ok ? $r('app.string.copied_to_clipboard') : $r('app.string.copy_failed')));
    });
  }

  private buildMoreMenuItems(): MenuElement[] {
    return [
      {
        value: getResourceString($r('app.string.comment_action_reply')),
        action: () => {
          if (this.onReplyClick) {
            this.onReplyClick(this.post);
          }
        }
      },
      {
        value: getResourceString($r('app.string.comment_action_copy')),
        action: () => {
          this.copySubPostText();
        }
      }
    ];
  }

  build() {
    Column() {
      // 作者行 + 更多菜单
      Row() {
        Row() {
          // #79 接入图片加载策略：shouldLoad=false 时返回空串，Image 组件显示 alt 占位图
          Image(getAvatarImageUrl(this.post.author.avatar, this.imageLoadType, this.isWifi))
            .width(30)
            .height(30)
            .borderRadius(15)
            .objectFit(ImageFit.Cover)
            .backgroundColor($r('app.color.input_background'))
            .alt($r('app.media.startIcon'))
            .border(this.isThreadAuthor ? { width: 1.5, color: this.themeState.accentText } : { width: 0 })
            .syncLoad(false)
            .interpolation(ImageInterpolation.Low)
            .onError(() => { /* 头像加载失败静默处理 */ })
            // #92 HitTestMode.Transparent：让触控穿透到父 List，避免 fling 期间碰到图片导致触控丢失
            .hitTestBehavior(HitTestMode.Transparent)

          Column() {
            Row({ space: 6 }) {
              Text(this.displayAuthorName)
                .fontSize(13.5)
                .fontColor($r('app.color.text_primary'))
                .fontWeight(600)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .constraintSize({ maxWidth: '62%' })

              AuthorBadgesRow({
                isAuthor: this.isThreadAuthor,
                isBawu: this.post.author.isBawu,
                level: this.post.author.level,
                isHot: this.isHot,
                themeState: this.themeState
              })
            }
            .alignItems(VerticalAlign.Center)

            Text(formatRelativeTime(this.post.createTime))
              .fontSize(11)
              .fontColor($r('app.color.text_caption'))
              .margin({ top: 2 })
          }
          .alignItems(HorizontalAlign.Start)
          .margin({ left: 8 })
          .layoutWeight(1)
        }
        .layoutWeight(1)
        .alignItems(VerticalAlign.Center)
        // #92 HitTestMode.Transparent：让触控穿透到父 List，避免 fling 期间碰到用户行导致触控丢失
        .hitTestBehavior(HitTestMode.Transparent)
        .onClick(() => {
          if (this.onAuthorClick) {
            this.onAuthorClick(this.post.author.portrait, this.post.author.name, this.post.author.uid);
          }
        })

        // 更多菜单（回复 / 复制内容）
        Row() {
          Image($r('app.media.ic_more'))
            .width(15)
            .height(15)
            .fillColor($r('app.color.text_caption'))
            .syncLoad(true)
            .interpolation(ImageInterpolation.Low)
            .hitTestBehavior(HitTestMode.Transparent)
        }
        .width(28)
        .height(28)
        .borderRadius(14)
        .justifyContent(FlexAlign.Center)
        .hitTestBehavior(HitTestMode.Block)
        .bindMenu(this.buildMoreMenuItems())
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      // 富文本内容（统一使用 RichContentText：安全链接校验 + 表情白名单 + BiDi 文本净化 + WCAG 强调色）
      RichContentText({
        fragments: this.post.fragments,
        fallbackText: this.post.content,
        themeState: this.themeState,
        fontSize: 14.5,
        lineHeight: 22,
        textColor: $r('app.color.text_primary'),
        emojiSize: 18,
        onAtClick: (uid: number, name: string) => {
          if (this.onAtClick) {
            this.onAtClick(uid, name);
          }
        },
        onLinkClick: (link: string) => {
          if (this.onLinkClick) {
            this.onLinkClick(link);
          }
        }
      })
        .margin({ top: 8 })

      // 操作行：快捷回复 + 原生 SymbolGlyph 弹跳点赞
      Row() {
        Row({ space: 4 }) {
          SymbolGlyph($r('sys.symbol.ellipsis_message'))
            .fontSize(15)
            .fontColor([$r('app.color.text_caption')])
            .hitTestBehavior(HitTestMode.Transparent)
          Text($r('app.string.reply_button_label'))
            .fontSize(12)
            .fontColor($r('app.color.text_caption'))
            .hitTestBehavior(HitTestMode.Transparent)
        }
        .alignItems(VerticalAlign.Center)
        .padding({ left: 0, right: 10, top: 6, bottom: 2 })
        .hitTestBehavior(HitTestMode.Block)
        .onClick(() => {
          if (this.onReplyClick) {
            this.onReplyClick(this.post);
          }
        })

        Row({ space: 4 }) {
          SymbolGlyph(this.post.isAgreed ? $r('sys.symbol.hand_thumbsup_fill') : $r('sys.symbol.hand_thumbsup'))
            .fontSize(15)
            .fontColor([this.post.isAgreed ? this.themeState.accentText : $r('app.color.text_caption')])
            .symbolEffect(new BounceSymbolEffect(EffectScope.WHOLE, EffectDirection.UP), this.agreeTrigger)
            .hitTestBehavior(HitTestMode.Transparent)
          if (this.post.agreeNum > 0) {
            Text(formatCount(this.post.agreeNum))
              .fontSize(12)
              .fontWeight(this.post.isAgreed ? FontWeight.Medium : FontWeight.Normal)
              .fontColor(this.post.isAgreed ? this.themeState.accentText : $r('app.color.text_caption'))
              .hitTestBehavior(HitTestMode.Transparent)
          }
        }
        .alignItems(VerticalAlign.Center)
        .margin({ left: 'auto' })
        .padding({ left: 10, right: 4, top: 6, bottom: 2 })
        .hitTestBehavior(HitTestMode.Block)
        .onClick(() => {
          if (!this.post.isAgreed) {
            this.agreeTrigger++;
          }
          if (this.onAgreeClick) {
            this.onAgreeClick(this.post);
          }
        })
      }
      .width('100%')
      .margin({ top: 8 })
    }
    .width('100%')
    .padding(14)
    .backgroundColor($r('app.color.card_background'))
    .borderRadius(RADIUS_CARD)
    .border({ width: BORDER_HAIRLINE, color: $r('app.color.divider') })
  }
}

// #163 [A4-S3] Navigation 路由表 @Builder：供 router_map.json 的 buildFunction 引用
@Builder
export function SubPostsPageBuilder() {
  SubPostsPage()
}

@ComponentV2
export struct SubPostsPage {
  @Local tid: number = 0;
  @Local pid: number = 0;
  @Local floor: number = 0;
  /** 主题帖楼主 uid（用于标记楼中楼内的楼主发言） */
  @Local threadAuthorUid: number = 0;
  /** 原楼层数据（可选，供顶部原楼层上下文卡片展示） */
  @Local parentPost: PostInfo | null = null;
  /** 楼中楼列表数据源（LazyForEach + CommonDataSource，长列表性能优化） */
  subPostsDataSource: CommonDataSource<SubPostInfo> = new CommonDataSource<SubPostInfo>();
  @Local isLoading: boolean = false;
  @Local isLoadingMore: boolean = false;
  @Local errorMessage: string = '';
  @Local hasMore: boolean = true;
  @Local currentPage: number = 1;
  @Local totalPages: number = 1;
  // #163 滚动器，绑定到 HdsNavDestination.bindToScrollable 实现标题栏滚动动态模糊
  private scroller: Scroller = new Scroller();
  @Local safeBottomState: SafeBottomState = connectSafeBottom();
  // #79 图片加载策略：通过 AppStorageV2 共享，SettingsPage 修改后自动响应
  @Local imageLoadTypeState: ImageLoadTypeState = connectImageLoadType();
  @Local isWifiState: IsWifiState = connectIsWifi();
  @Local themeState: ThemeState = connectTheme();
  // #201 沉浸光感材质强度档位（与 MainPage 共享，SettingsPage 修改后自动响应）
  @Local materialLevelState: MaterialLevelState = connectMaterialLevel();
  // 状态栏高度（vp），沉浸式避让状态栏，默认 36，aboutToAppear 动态获取
  @Local statusBarHeight: number = 36;
  // #88 楼中楼点赞防重复点击标志位，请求 in-flight 期间拒绝再次点击
  // 改为 private 字段：点赞状态变化无需触发整页 build，仅作为防抖锁，
  // 避免 @Local 变化引起 SubPostsPage build 重新执行（包含 LazyForEach 重建风险）
  private isProcessingSubPostAgree: boolean = false;
  // 内嵌回复框（bindSheet 半模态）：showReplySheet 控制显隐，replyTarget 持有回复目标参数
  @Local showReplySheet: boolean = false;
  @Local replyTarget: ReplyTarget = new ReplyTarget();
  // #84 bindSheet onAppear 中 setTimeout 句柄，aboutToDisappear 时清理避免页面销毁后回调 requestFocus 报错
  private replyFocusTimer: number = -1;
  // 回帖成功后滚动定位 setTimeout 句柄，aboutToDisappear 时清理避免页面销毁后回调报错
  private scrollTimer: number = -1;
  // 组件是否已销毁标志位：aboutToDisappear 置 true，所有 async 任务完成后检查，
  // 避免页面销毁后修改 @Local 触发警告或操作已销毁的 dataSource
  // 用 private 而非 @Local：标志位变化无需触发 UI 重渲染（对齐 ThreadPage.ets / isProcessingSubPostAgree 惯例）
  private isDestroyed: boolean = false;

  // Toast 提示 helper（API 12+ 推荐用 UIContext.getPromptAction() 替代全局 promptAction）
  private showToast(message: string): void {
    this.getUIContext().getPromptAction().showToast({ message });
  }

  async aboutToAppear() {
    // 路由参数必须在首次 await 之前同步提取，避免 await 期间栈顶变化导致参数串页
    const paramsStack: Object[] = RouterUtil.getStack().getParamByName(RouterUtil.ROUTE_SUB_POSTS_PAGE) as Object[];
    if (paramsStack && paramsStack.length > 0) {
      const params = paramsStack[paramsStack.length - 1] as SubPostsNavParams;
      if (params) {
        const tidVal: number = Number(params.tid);
        const pidVal: number = Number(params.pid);
        const floorVal: number = Number(params.floor);
        const authorUidVal: number = Number(params.threadAuthorUid);
        if (!Number.isNaN(tidVal) && tidVal > 0) {
          this.tid = tidVal;
        }
        if (!Number.isNaN(pidVal) && pidVal > 0) {
          this.pid = pidVal;
        }
        if (!Number.isNaN(floorVal) && floorVal > 0) {
          this.floor = floorVal;
        }
        if (!Number.isNaN(authorUidVal) && authorUidVal > 0) {
          this.threadAuthorUid = authorUidVal;
        }
        if (params.parentPost !== undefined && params.parentPost !== null && params.parentPost.pid > 0) {
          this.parentPost = params.parentPost;
          if (this.floor <= 0 && params.parentPost.floor > 0) {
            this.floor = params.parentPost.floor;
          }
        }
      }
    }
    // 获取状态栏高度，用于内容区 padding top 避让 titleBar
    try {
      this.statusBarHeight = await getStatusBarHeight(this.getUIContext());
    } catch (err) {
      Logger.error(TAG, `[SubPostsPage] getStatusBarHeight failed: ${(err as Error).message}`);
    }
    if (this.isDestroyed) {
      return;
    }
    this.loadSubPosts(true).catch((err: Error) => {
      Logger.error(TAG, `[SubPostsPage] loadSubPosts failed: ${err.message}`);
    });
  }

  private getNormalizedFloor(): number {
    return normalizeFloorNumber(this.floor);
  }

  private handleLinkClick(link: string): void {
    handleSafeLinkClick(link, this.getUIContext(), (tid: number, seeLz: boolean) => {
      RouterUtil.push(RouterUtil.ROUTE_THREAD_PAGE, new ThreadNavParams(tid, seeLz));
    });
  }

  // #84 aboutToDisappear：清理 setTimeout 句柄 + 关闭 sheet，避免页面销毁后回调引用已销毁组件
  aboutToDisappear(): void {
    // 标记组件已销毁，所有进行中的 async 任务完成后检查此标志，
    // 避免修改已销毁组件的 @Local 或操作已销毁的 dataSource
    this.isDestroyed = true;
    if (this.replyFocusTimer >= 0) {
      clearTimeout(this.replyFocusTimer);
      this.replyFocusTimer = -1;
    }
    if (this.scrollTimer >= 0) {
      clearTimeout(this.scrollTimer);
      this.scrollTimer = -1;
    }
    // 关闭回复 sheet，避免 sheet 内 ReplyBox 闭包引用已销毁组件
    this.showReplySheet = false;
  }

  /**
   * 加载楼中楼列表
   * @param isRefresh true 重置到目标页并整列表替换（setData），false 顺序加载更多（追加）
   * @param page 可选显式页码（回帖成功后跳最后一页用），缺省时 isRefresh→第 1 页 / 否则下一页
   */
  async loadSubPosts(isRefresh: boolean, page?: number): Promise<void> {
    if (this.tid <= 0 || this.pid <= 0) {
      this.errorMessage = getResourceString($r('app.string.subposts_invalid_params'));
      return;
    }
    if (!isRefresh) {
      if (this.isLoadingMore || !this.hasMore || this.isLoading) {
        return;
      }
    }
    if (isRefresh) {
      this.isLoading = true;
      this.isLoadingMore = false;  // refresh 时重置 loadMore 状态，避免状态残留竞态
      this.errorMessage = '';
    } else {
      this.isLoadingMore = true;
    }
    const targetPn: number = (page !== undefined && page > 0)
      ? page
      : (isRefresh ? 1 : this.currentPage + 1);
    try {
      const result = await TiebaAPI.getComments(this.tid, this.pid, targetPn);
      // 页面可能在 await 期间销毁，检查标志位避免修改已销毁组件的 @Local 和 dataSource
      if (this.isDestroyed) {
        return;
      }
      if (isRefresh) {
        this.subPostsDataSource.setData(result.subPosts);
      } else {
        // 加载更多：追加到列表末尾（增量通知，避免全量 reload）
        this.subPostsDataSource.appendData(result.subPosts);
      }
      this.currentPage = result.currentPage;
      this.totalPages = result.totalPages;
      this.hasMore = result.hasMore;
    } catch (err) {
      // 页面可能在 await 期间销毁，检查标志位避免修改已销毁组件的 @Local
      if (this.isDestroyed) {
        return;
      }
      this.errorMessage = (err as Error).message || getResourceString($r('app.string.subposts_load_failed'));
    } finally {
      // P1 #4：finally 块也需 isDestroyed 守卫，避免页面在 await 期间销毁后
      // 写入已销毁组件的 @Local 触发 "state lock on destroyed component" 告警
      if (!this.isDestroyed) {
        if (isRefresh) {
          this.isLoading = false;
        } else {
          this.isLoadingMore = false;
        }
      }
    }
  }

  /** 楼中楼点赞 toggle。复用 TiebaAPI.agree/unagree(tid, spid, true)，乐观更新 + 失败回滚 */
  async toggleSubPostAgree(post: SubPostInfo): Promise<void> {
    // 防御：未登录提示
    if (post.spid <= 0) {
      return;
    }
    // 防重复点击：上一次点赞请求未完成时拒绝再次触发
    if (this.isProcessingSubPostAgree) {
      return;
    }
    this.isProcessingSubPostAgree = true;
    // #121 触感反馈：楼中楼点赞属于强调交互，触发重震动
    VibratorUtil.heavy();
    // 乐观更新
    const prevAgreed: boolean = post.isAgreed;
    const prevAgreeNum: number = post.agreeNum;
    if (post.isAgreed) {
      post.isAgreed = false;
      post.agreeNum = Math.max(0, post.agreeNum - 1);
    } else {
      post.isAgreed = true;
      post.agreeNum = post.agreeNum + 1;
    }
    try {
      if (prevAgreed) {
        await TiebaAPI.unagree(this.tid, post.spid, true);
      } else {
        await TiebaAPI.agree(this.tid, post.spid, true);
      }
      // 页面可能在 await 期间销毁，检查标志位避免后续操作已销毁组件
      if (this.isDestroyed) {
        return;
      }
    } catch (err) {
      // 页面可能在 await 期间销毁，检查标志位避免修改已销毁组件的 post 字段和调用 getUIContext
      if (this.isDestroyed) {
        return;
      }
      // 回滚
      post.isAgreed = prevAgreed;
      post.agreeNum = prevAgreeNum;
      const msg: string = (err as Error).message || getResourceString($r('app.string.follow_operation_failed'));
      this.showToast(msg);
    } finally {
      this.isProcessingSubPostAgree = false;
    }
  }

  /** 回帖成功后定位：评论按时间正序，新评论在末页末尾，加载最后一页并滚动到底部 */
  private locateAfterReply(): void {
    const targetPn: number = this.totalPages > 0 ? this.totalPages : 1;
    this.loadSubPosts(true, targetPn).then(() => {
      if (this.isDestroyed) {
        return;
      }
      // 回帖可能使总页数 +1（取页时 totalPages 还是旧值），仍有多页时对最新末页补取一次
      if (this.hasMore && this.currentPage < this.totalPages) {
        this.locateAfterReply();
        return;
      }
      this.scrollToBottomSoon();
    }).catch((err: Error) => {
      Logger.error(TAG, `[SubPostsPage] locateAfterReply failed: ${err.message}`);
    });
  }

  /** 列表布局就绪后滚动到底部（定时器模式对齐 ThreadPage.scrollToBottomSoon） */
  private scrollToBottomSoon(): void {
    if (this.scrollTimer >= 0) {
      clearTimeout(this.scrollTimer);
    }
    this.scrollTimer = setTimeout(() => {
      this.scrollTimer = -1;
      if (!this.isDestroyed) {
        this.scroller.scrollEdge(Edge.Bottom);
      }
    }, REPLY_LOCATE_SCROLL_DELAY_MS);
  }

  /** 点击作者跳转用户主页 */
  navigateToUserProfile(portrait: string, userName: string, uid: number): void {
    // 防御：uid<=0 且 portrait 为空时无法查询用户资料，跳过跳转
    if (uid <= 0 && portrait.length === 0) {
      Logger.warn(TAG, `[SubPostsPage] navigateToUserProfile skipped: uid=${uid}, portrait empty`);
      return;
    }
    // #165 路由迁移：router.pushUrl → RouterUtil.push
    RouterUtil.push(RouterUtil.ROUTE_USER_PROFILE_PAGE,
      new UserProfileNavParams(portrait, userName, uid));
  }

  /**
   * 打开内嵌回复框（bindSheet 半模态）
   * 替代原 navigateToReply 跳转 ReplyPage 方案
   * 楼中楼的楼中楼：subPostId 传 spid，被回复者为该楼中楼作者
   * 普通楼中楼回复（不带 spid）：subPostId 不传，回复的是该楼层
   */
  openReplyBox(replyTargetSubPost?: SubPostInfo): void {
    const newTarget: ReplyTarget = new ReplyTarget();
    newTarget.tid = this.tid;
    newTarget.fid = 0;  // 楼中楼回复时 fid 非必传（v_fid/v_fname 留空）
    newTarget.forumName = '';
    newTarget.postId = this.pid;  // 被回复楼层 pid
    if (replyTargetSubPost !== undefined) {
      newTarget.subPostId = replyTargetSubPost.spid;
      newTarget.replyUid = replyTargetSubPost.author.uid;
      newTarget.replyUserName = replyTargetSubPost.author.name;
      newTarget.replyUserPortrait = replyTargetSubPost.author.portrait;
      newTarget.floor = replyTargetSubPost.floor;
      // #243/#244 楼中楼回复时把 SubPostInfo 转换为 PostInfo 传入 originalPost
      // 转换映射：spid→pid、author/fragments/floor/createTime/content 直接复用
      // ReplyBox 内通过 originalPost.pid > 0 判断显示预览卡片
      const originalPost: PostInfo = new PostInfo();
      originalPost.pid = replyTargetSubPost.spid;
      originalPost.author = replyTargetSubPost.author;
      originalPost.fragments = replyTargetSubPost.fragments;
      originalPost.floor = replyTargetSubPost.floor;
      originalPost.createTime = replyTargetSubPost.createTime;
      originalPost.content = replyTargetSubPost.content;
      newTarget.originalPost = originalPost;
    } else if (this.parentPost !== null && this.parentPost.pid > 0) {
      newTarget.replyUid = this.parentPost.author.uid;
      newTarget.replyUserName = this.parentPost.author.name;
      newTarget.replyUserPortrait = this.parentPost.author.portrait;
      newTarget.floor = this.parentPost.floor;
      newTarget.originalPost = this.parentPost;
    }
    // 重新赋值整个 ReplyTarget 实例触发 @Local 刷新
    this.replyTarget = newTarget;
    this.showReplySheet = true;
  }

  /** 原楼层上下文卡片（放在楼中楼列表顶部，避免进入楼中楼后丢失主楼层语境） */
  @Builder
  ParentPostContextCard() {
    if (this.parentPost !== null && this.parentPost.pid > 0) {
      Column() {
        Column() {
          Row() {
            Row() {
              Image(getAvatarImageUrl(this.parentPost.author.avatar, this.imageLoadTypeState.value, this.isWifiState.value))
                .width(30)
                .height(30)
                .borderRadius(15)
                .objectFit(ImageFit.Cover)
                .backgroundColor($r('app.color.input_background'))
                .alt($r('app.media.startIcon'))
                .border(
                  this.parentPost.author.uid > 0 && this.parentPost.author.uid === this.threadAuthorUid
                    ? { width: 1.5, color: this.themeState.accentText }
                    : { width: 0 }
                )
                .syncLoad(false)
                .interpolation(ImageInterpolation.Low)
                .hitTestBehavior(HitTestMode.Transparent)

              Column() {
                Row({ space: 6 }) {
                  Text(resolveAuthorDisplayName(this.parentPost.author))
                    .fontSize(13.5)
                    .fontWeight(600)
                    .fontColor($r('app.color.text_primary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .constraintSize({ maxWidth: '52%' })

                  AuthorBadgesRow({
                    isAuthor: this.parentPost.author.uid > 0 && this.parentPost.author.uid === this.threadAuthorUid,
                    isBawu: this.parentPost.author.isBawu,
                    level: this.parentPost.author.level,
                    isHot: false,
                    themeState: this.themeState
                  })
                }
                .alignItems(VerticalAlign.Center)

                Text(formatRelativeTime(this.parentPost.createTime))
                  .fontSize(11)
                  .fontColor($r('app.color.text_caption'))
                  .margin({ top: 2 })
              }
              .alignItems(HorizontalAlign.Start)
              .margin({ left: 8 })
              .layoutWeight(1)
            }
            .layoutWeight(1)
            .alignItems(VerticalAlign.Center)
            .hitTestBehavior(HitTestMode.Block)
            .onClick(() => {
              if (this.parentPost !== null) {
                this.navigateToUserProfile(
                  this.parentPost.author.portrait,
                  this.parentPost.author.name,
                  this.parentPost.author.uid
                );
              }
            })

            Text($r('app.string.subposts_parent_floor_badge'))
              .fontSize(10)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.themeState.accentText)
              .padding({ left: 7, right: 7, top: 2.5, bottom: 2.5 })
              .backgroundColor(this.themeState.badgeBg)
              .borderRadius(RADIUS_PILL)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          RichContentText({
            fragments: this.parentPost.fragments,
            fallbackText: this.parentPost.content,
            themeState: this.themeState,
            fontSize: 14,
            lineHeight: 21,
            textColor: $r('app.color.comment_text'),
            emojiSize: 18,
            maxLines: 6,
            onAtClick: (uid: number, name: string) => {
              this.navigateToUserProfile('', name, uid);
            },
            onLinkClick: (link: string) => {
              this.handleLinkClick(link);
            }
          })
            .margin({ top: 8 })
        }
        .width('100%')
        .padding({ left: 10 })
        .border({
          width: { left: 2.5 },
          color: $r('app.color.comment_accent_bar')
        })
      }
      .width('100%')
      .padding({ left: 12, right: 14, top: 12, bottom: 12 })
      .backgroundColor($r('app.color.comment_surface'))
      .borderRadius(RADIUS_CARD)
      .border({ width: BORDER_HAIRLINE, color: $r('app.color.comment_surface_border') })
    }
  }

  /** 底部常驻快捷回复栏（解决空楼中楼列表无回复入口的问题） */
  @Builder
  BottomQuickReplyBar() {
    if (this.tid > 0 && this.pid > 0) {
      Row() {
        Row({ space: 8 }) {
          SymbolGlyph($r('sys.symbol.ellipsis_message'))
            .fontSize(16)
            .fontColor([$r('app.color.text_caption')])
          Text(
            this.getNormalizedFloor() > 0
              ? getResourceString($r('app.string.subposts_reply_floor_placeholder', this.getNormalizedFloor()))
              : getResourceString($r('app.string.subposts_reply_placeholder'))
          )
            .fontSize(14)
            .fontColor($r('app.color.text_caption'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
        }
        .width('100%')
        .height(40)
        .padding({ left: 14, right: 14 })
        .alignItems(VerticalAlign.Center)
        .backgroundColor($r('app.color.comment_surface'))
        .borderRadius(RADIUS_PILL)
        .border({ width: BORDER_HAIRLINE, color: $r('app.color.comment_surface_border') })
        .hitTestBehavior(HitTestMode.Block)
        .onClick(() => {
          this.openReplyBox();
        })
      }
      .width('100%')
      .padding({
        left: 14,
        right: 14,
        top: 10,
        bottom: 10 + this.safeBottomState.value
      })
      .backgroundColor($r('app.color.card_background'))
      .border({ width: { top: BORDER_HAIRLINE }, color: $r('app.color.divider') })
    }
  }

  /** 回复框 builder：通过 bindSheet 半模态弹出，ReplyBox 内部管理状态 */
  @Builder
  ReplySheetBuilder() {
    ReplyBox({
      tid: this.replyTarget.tid,
      fid: this.replyTarget.fid,
      forumName: this.replyTarget.forumName,
      postId: this.replyTarget.postId,
      subPostId: this.replyTarget.subPostId,
      replyUid: this.replyTarget.replyUid,
      replyUserName: this.replyTarget.replyUserName,
      replyUserPortrait: this.replyTarget.replyUserPortrait,
      floor: this.replyTarget.floor,
      originalPost: this.replyTarget.originalPost,
      onSentSuccess: () => {
        this.showReplySheet = false;
        // 回帖成功后加载最后一页并滚动到底部，让刚发的评论可见
        // （原先刷新第 1 页且不滚动，多页楼中楼刷新后看不到自己的评论）
        this.locateAfterReply();
      },
      onClose: () => {
        this.showReplySheet = false;
      }
    })
  }

  build() {
    // #163 [A4-S3] HdsNavDestination 包装：titleBar 沉浸光感材质 + GRADIENT_BLUR 滚动模糊
    HdsNavDestination() {
      Column() {
        // 内容区
        if (this.isLoading && this.subPostsDataSource.totalCount() === 0) {
          LoadingView({ message: getResourceString($r('app.string.loading')) })
            .layoutWeight(1)
        } else if (this.errorMessage.length > 0 && this.subPostsDataSource.totalCount() === 0) {
          ErrorView({
            message: this.errorMessage,
            onRetryClick: () => this.loadSubPosts(true).catch((err: Error) => {
              Logger.error(TAG, `[SubPostsPage] loadSubPosts retry failed: ${err.message}`);
            })
          })
            .layoutWeight(1)
        } else if (this.subPostsDataSource.totalCount() === 0) {
          Column() {
            if (this.parentPost !== null && this.parentPost.pid > 0) {
              Column() {
                this.ParentPostContextCard()
              }
              .width('100%')
              .padding({ left: 12, right: 12, top: 8 })
            }
            Column({ space: 10 }) {
              Text($r('app.string.subposts_empty'))
                .fontSize(14)
                .fontColor($r('app.color.text_secondary'))
                .textAlign(TextAlign.Center)
              Text($r('app.string.comment_write_first'))
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.themeState.accentText)
                .padding({ left: 16, right: 16, top: 8, bottom: 8 })
                .backgroundColor(this.themeState.badgeBg)
                .borderRadius(RADIUS_PILL)
                .hitTestBehavior(HitTestMode.Block)
                .onClick(() => {
                  this.openReplyBox();
                })
            }
            .width('100%')
            .layoutWeight(1)
            .justifyContent(FlexAlign.Center)
            .alignItems(HorizontalAlign.Center)
          }
          .width('100%')
          .layoutWeight(1)
        } else {
          List({ scroller: this.scroller }) {
            if (this.parentPost !== null && this.parentPost.pid > 0) {
              ListItem() {
                this.ParentPostContextCard()
              }
              .margin({ top: 6, bottom: 8 })
            }

            LazyForEach(this.subPostsDataSource, (post: SubPostInfo) => {
              ListItem() {
                SubPostItemView({
                  post: post,
                  themeState: this.themeState,
                  isThreadAuthor: post.author.uid > 0 && post.author.uid === this.threadAuthorUid,
                  imageLoadType: this.imageLoadTypeState.value,
                  isWifi: this.isWifiState.value,
                  onAgreeClick: (p: SubPostInfo) => {
                    this.toggleSubPostAgree(p).catch((err: Error) => {
                      Logger.error(TAG, `[SubPostsPage] toggleSubPostAgree failed: ${err.message}`);
                    });
                  },
                  onReplyClick: (p: SubPostInfo) => {
                    this.openReplyBox(p);
                  },
                  onAuthorClick: (portrait: string, name: string, uid: number) => {
                    this.navigateToUserProfile(portrait, name, uid);
                  },
                  onAtClick: (uid: number, name: string) => {
                    // @碎片只含 uid + 昵称，portrait 传空串（getUserProfile 支持 uid-only 查询）
                    this.navigateToUserProfile('', name, uid);
                  },
                  onLinkClick: (link: string) => {
                    this.handleLinkClick(link);
                  }
                })
              }
              .margin({ top: SUB_POST_ITEM_VERTICAL_MARGIN, bottom: SUB_POST_ITEM_VERTICAL_MARGIN })
            }, (post: SubPostInfo, index: number) => `${post.spid}`)

            // 加载更多 / 已加载全部
            ListItem() {
              if (this.isLoadingMore) {
                Row() {
                  Text($r('app.string.loading_more'))
                    .fontSize(14)
                    .fontColor($r('app.color.text_caption'))
                }
                .width('100%')
                .height(LOAD_MORE_ITEM_HEIGHT)
                .justifyContent(FlexAlign.Center)
              } else if (this.hasMore) {
                Row() {
                  Text($r('app.string.click_to_load_more'))
                    .fontSize(14)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(this.themeState.accentText)
                }
                .width('100%')
                .height(LOAD_MORE_ITEM_HEIGHT)
                .justifyContent(FlexAlign.Center)
                .onClick(() => {
                  this.loadSubPosts(false).catch((err: Error) => {
                    Logger.error(TAG, `[SubPostsPage] loadMore failed: ${err.message}`);
                  });
                })
              } else {
                Row() {
                  Text($r('app.string.no_more_posts'))
                    .fontSize(12)
                    .fontColor($r('app.color.text_caption'))
                }
                .width('100%')
                .height(LOAD_MORE_ITEM_HEIGHT)
                .justifyContent(FlexAlign.Center)
              }
            }
          }
          .layoutWeight(1)
          .padding({ left: 12, right: 12 })
          .backgroundColor($r('app.color.page_background'))
          // #194 cachedCount 第二个参数 true 防止列表穿透到 titleBar 下方后消失
          .cachedCount(LIST_CACHED_COUNT, true)
          // #194 clip(false) 让内容穿透到 titleBar 下方，titleBar 对穿透内容做模糊
          .clip(false)
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring)
          .onReachEnd(() => {
            this.loadSubPosts(false).catch((err: Error) => {
              Logger.error(TAG, `[SubPostsPage] onReachEnd loadMore failed: ${err.message}`);
            });
          })
        }

        // 底部常驻快捷回复栏
        this.BottomQuickReplyBar()
      }
      .width('100%')
      .height('100%')
      .padding({ top: this.statusBarHeight + TITLE_BAR_HEIGHT })
      .backgroundColor($r('app.color.page_background'))
      // 内嵌回复框（bindSheet 半模态）
      .bindSheet($$this.showReplySheet, this.ReplySheetBuilder(), {
        // #244 沉浸式 sheet 同步适配（与 ThreadPage 一致）
        // 移除系统三件套（title/dragBar/showClose），改 SheetSize.LARGE 接近全屏
        // 自定义顶栏由 ReplyBox 内部 @Builder TopBar() 提供
        height: SheetSize.LARGE,
        backgroundColor: $r('app.color.card_background'),
        // #296 应用级沉浸光感开启后显式关闭本 sheet 材质（与 ThreadPage 一致）：
        // 输入面需稳定对比度，接近全屏的实时模糊 GPU/功耗开销大；API<26 设备行为不变
        systemMaterial: resolveReplySheetMaterial(),
        showClose: false,
        // 沉浸式全屏窗口下内置键盘避让（TRANSLATE_AND_RESIZE / RESIZE_ONLY）实测均不压缩 LARGE 面板，
        // 置 NONE 关闭，由 ReplyBox 监听 keyboardHeightChange 手动加底部 padding 避让
        keyboardAvoidMode: SheetKeyboardAvoidMode.NONE,
        onAppear: () => {
          // #88 键盘避让：sheet 出现后主动让 TextArea 获焦，触发输入法弹出
          // setTimeout(0) 让出当前任务队列，等 sheet 布局完成后再 requestFocus，
          // 避免在 sheet 未完成挂载时 requestFocus 找不到 key 导致焦点失效
          // try-catch 包裹：防御 sheet 销毁竞态下 requestFocus 抛错导致崩溃
          this.replyFocusTimer = setTimeout(() => {
            this.replyFocusTimer = -1;
            try {
              this.getUIContext().getFocusController().requestFocus('replyTextArea');
            } catch (err) {
              Logger.warn(TAG, `[SubPostsPage] requestFocus failed: ${(err as Error).message}`);
            }
          }, 0);
        },
        onWillDismiss: ((dismissAction: DismissSheetAction) => {
          // 关闭前主动收起键盘 + 清理焦点
          try {
            inputMethod.getController().stopInputSession();
          } catch (err) {
            Logger.warn(TAG, `[SubPostsPage] stopInputSession failed: ${(err as Error).message}`);
          }
          this.getUIContext().getFocusController().clearFocus();
          dismissAction.dismiss();
        })
      })
    }
    .titleBar({
      content: {
        title: {
          mainTitle: this.getNormalizedFloor() > 0
            ? getResourceString($r('app.string.subposts_title', this.getNormalizedFloor()))
            : getResourceString($r('app.string.comment_label'))
        }
      },
      style: {
        scrollEffectOpts: {
          enableScrollEffect: true,
          scrollEffectType: ScrollEffectType.GRADIENT_BLUR
        },
        systemMaterialEffect: {
          materialType: MATERIAL_TYPE_IMMERSIVE,
          materialLevel: resolveMaterialLevel(this.materialLevelState.value)
        }
      },
      // 避让状态栏：setWindowLayoutFullScreen(true) 全屏模式下 titleBar 默认不避让状态栏，
      // 需显式设置 avoidLayoutSafeArea: true 让 titleBar 内容（标题/按钮）避让状态栏
      avoidLayoutSafeArea: true
    })
    .bindToScrollable([this.scroller])
    .backgroundColor($r('app.color.page_background'))
  }
}
