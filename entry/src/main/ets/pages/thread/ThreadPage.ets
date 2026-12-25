import {
  HdsNavDestination,
  HdsTabs,
  HdsTabsController,
  ScrollEffectType,
  hdsMaterial
} from '@kit.UIDesignKit';
import { common } from '@kit.AbilityKit';
import { systemShare } from '@kit.ShareKit';
import { inputMethod } from '@kit.IMEKit';
import { TiebaAPI } from '../../api/TiebaAPI';
import { PostInfo, SubPostInfo, MediaInfo, ContentFragment, ContentFragmentType, SelfFollowForum, PageData, UserInfo } from '../../model/ForumModels';
import { PbPageResult } from '../../proto/PbPageProto';
import { ImageLoadTypeState, IsWifiState, ThreadFloatingBarState, connectImageLoadType, connectIsWifi, connectThreadFloatingBar, MaterialLevelState, connectMaterialLevel, ThreadCommentPreviewState, connectThreadCommentPreview } from '../../model/AppStorageV2Models';
import { MATERIAL_TYPE_IMMERSIVE, resolveMaterialLevel } from '../../theme/MaterialUtil';
import { LoadingView } from '../../components/LoadingView';
import { ErrorView } from '../../components/ErrorView';
import {
  ReplyBox,
  ReplyTarget,
  REPLY_MODE_KEYBOARD,
  REPLY_MODE_EMOJI,
  REPLY_MODE_IMAGE,
  REPLY_MODE_MENTION
} from '../../components/ReplyBox';
import { BaseViewModel, FetchDataResult } from '../../viewmodel/BaseViewModel';
import { getResourceString } from '../../utils/ResourceUtil';
import { getStatusBarHeight } from '../../utils/StatusBarUtil';
import { CommonDataSource } from '../../utils/CommonDataSource';
import { formatRelativeTime } from '../../utils/TimeUtil';
import { formatCount } from '../../utils/FormatUtil';
import { getMediaImageUrl, getAvatarImageUrl, shouldLoad } from '../../utils/ImageLoadUtil';
import { generateAppLinkingUrl, buildThreadShareUrl } from '../../utils/AppLinkingUtil';
import { VideoCoverPlaceholder } from '../../components/VideoPlayer';
import { connectTheme, ThemeState } from '../../theme/ThemeManager';
import { RADIUS_SM, RADIUS_CARD, RADIUS_PILL, BORDER_HAIRLINE } from '../../theme/DesignTokens';
import { VibratorUtil } from '../../utils/VibratorUtil';
import { RouterUtil, ThreadNavParams, SubPostsNavParams, UserProfileNavParams, ImageViewerNavParams } from '../../utils/RouterUtil';
import { Logger } from '../../utils/Logger';
// #API26 碰一碰分享：注册/注销跨端轻碰事件，分享数据构造复用 buildThreadShareData
import { registerKnockShare, unregisterKnockShare, buildHyperlinkShareData } from '../../utils/KnockShareUtil';
import { RichContentText, SubPostPreviewLine, AuthorBadgesRow } from '../../components/RichContentText';
import { handleSafeLinkClick, copyTextToClipboard } from '../../utils/SafeLinkUtil';
import {
  resolveAuthorDisplayName,
  normalizeFloorNumber,
  shouldCollapseLongComment,
  isHotComment,
  sortSubPostPreviews,
  extractVideoFragments,
  extractCopyableCommentText,
  formatForumDisplayName,
  MentionCandidate,
  buildMentionCandidates
} from '../../utils/CommentRenderUtil';

const TAG: string = 'ThreadPage';

// loadPreviousPage 加载成功后滚动到首条回复的延迟（ms），等待 LazyForEach 渲染就绪
const SCROLL_TO_FIRST_REPLY_DELAY_MS: number = 100;
// 回帖成功后滚动定位的延迟（ms），等待数据源变化后列表完成布局
const REPLY_LOCATE_SCROLL_DELAY_MS: number = 100;
// 回复排序：正序（新回复在列表末尾/末页）
const SORT_ASC: number = 0;
// 楼主楼层号（floor==1 表示楼主首楼，对齐服务端 protobuf 字段）
const FIRST_FLOOR_NUMBER: number = 1;
// 加载上一页成功后滚动到首条新回复的索引（跳过 LoadPreviousBtn 本身）
const SCROLL_TO_NEW_REPLY_INDEX: number = 1;
// #194 HdsNavDestination titleBar 高度（mini 模式约 48vp），用于内容区顶部占位避让
const TITLE_BAR_HEIGHT: number = 48;
// 悬浮底栏高度（HdsTabs barHeight，54vp 给图标+文字留足纵向呼吸感防截断）
const FLOATING_BAR_HEIGHT: number = 54;
// 悬浮底栏侧边距（与 MainPage 对齐 16vp，释放横向空间避免按钮小字截断）
const FLOATING_BAR_SIDE_MARGIN: number = 16;
// 悬浮底栏底部边距（HdsTabs barFloatingStyle.barBottomMargin，上抬 20vp 离屏幕底部）
const FLOATING_BAR_BOTTOM_MARGIN: number = 20;
// #252 楼中楼预览最多渲染条数（对齐安卓版 ThreadPage.kt 预览数量限制，避免服务端返回过多撑爆卡片）
const SUB_POST_PREVIEW_MAX: number = 3;
// 长评论折叠态最大显示行数
const LONG_COMMENT_COLLAPSED_LINES: number = 8;
// 排序枚举常量：0=正序 / 1=倒序 / 2=热门
const SORT_DESC: number = 1;
const SORT_HOT: number = 2;

class ThreadViewModel extends BaseViewModel<PostInfo> {
  private tid: number = 0;
  // #70 只看楼主 + 回复排序（0=正序ASC, 1=倒序DESC, 2=热门HOT，对齐 Android ThreadSortType）
  private onlyAuthor: boolean = false;
  private sort: number = 0;
  threadTitle: string = '';
  threadReplyNum: number = 0;
  threadAuthorUid: number = 0;
  threadAuthor: UserInfo = new UserInfo();
  threadAgreeNum: number = 0;
  threadIsAgreed: boolean = false;
  threadForumName: string = '';
  forumAvatar: string = '';
  threadViewNum: number = 0;
  threadCreateTime: number = 0;
  /** #74 贴吧 id（回帖 API 必传字段） */
  forumId: number = 0;
  // #72 加载上一页相关状态
  hasPrev: boolean = false;           // 服务端返回的 has_prev
  totalPage: number = 1;              // 服务端返回的 total_page
  currentPageMin: number = 1;         // 当前列表最小页码（加载上一页后递减）
  currentPageMax: number = 1;         // 当前列表最大页码（loadMore 后递增）
  isLoadingPrevious: boolean = false; // 正在加载上一页
  lastPrevList: PostInfo[] = [];      // 最近一次加载上一页返回的列表（前置插入用）
  // 楼主楼层（floor==1）的正文 fragments 和图片 mediaList
  // 信息栏合并显示标题 + 楼主正文 + 楼主图片，避免标题与内容分开
  firstPostFragments: ContentFragment[] = [];
  firstPostMediaList: MediaInfo[] = [];

  setTid(id: number): void {
    this.tid = id;
  }

  getTid(): number {
    return this.tid;
  }

  setOnlyAuthor(onlyAuthor: boolean): void {
    this.onlyAuthor = onlyAuthor;
  }

  setSort(sort: number): void {
    this.sort = sort;
  }

  protected async fetchData(page: number, isRefresh: boolean): Promise<FetchDataResult<PostInfo>> {
    const result = await TiebaAPI.getPosts({
      threadId: this.tid,
      page: page,
      onlyAuthor: this.onlyAuthor,
      sort: this.sort
    });
    this.threadTitle = result.thread.title;
    if (isRefresh) {
      this.updateThreadInfo(result);
      // #72 刷新时重置页码范围
      this.hasPrev = result.posts.hasPrev;
      this.totalPage = result.posts.totalPage;
      this.currentPageMin = result.posts.currentPage;
      this.currentPageMax = result.posts.currentPage;
    } else {
      // loadMore 时更新最大页码和 hasPrev/totalPage
      this.hasPrev = result.posts.hasPrev;
      this.totalPage = result.posts.totalPage;
      this.currentPageMax = result.posts.currentPage;
    }
    const filteredList: PostInfo[] = this.filterFirstPostAndBuildFallback(result);
    return {
      list: filteredList,
      hasMore: result.posts.hasMore,
      currentPage: result.posts.currentPage
    };
  }

  /**
   * 更新主题帖字段（标题/作者/回复数/点赞数/吧名/浏览数/创建时间/forumId）
   * fetchData(isRefresh) 和 jumpToPage 共用，避免字段同步逻辑重复
   */
  private updateThreadInfo(result: PbPageResult): void {
    this.threadTitle = result.thread.title;
    this.threadAuthorUid = result.thread.author.uid;
    this.threadAuthor = result.thread.author;
    this.threadReplyNum = result.thread.replyNum;
    this.threadAgreeNum = result.thread.agreeNum;
    this.threadIsAgreed = result.thread.isAgreed;
    this.threadForumName = result.thread.forumName;
    this.forumAvatar = result.forum.avatar.length > 0
      ? result.forum.avatar
      : result.thread.forumInfo.avatar;
    this.threadViewNum = result.thread.viewNum;
    this.threadCreateTime = result.thread.createTime;
    this.forumId = result.forumId > 0 ? result.forumId : result.thread.forumInfo.id;
  }

  /**
   * 过滤楼主楼层（floor==1）并构造正文 fallback
   * 楼主楼层提取 fragments + mediaList 到信息栏合并显示，列表中过滤掉 floor==1 避免重复
   * fallback：floor==1 不在当前页时用 thread.content 纯文本构造 TEXT fragment 兜底，保证正文不丢
   * fetchData 和 jumpToPage 共用此逻辑
   */
  private filterFirstPostAndBuildFallback(result: PbPageResult): PostInfo[] {
    const filteredList: PostInfo[] = [];
    for (let i = 0; i < result.posts.list.length; i++) {
      const post: PostInfo = result.posts.list[i];
      if (post.floor === FIRST_FLOOR_NUMBER) {
        // 楼主楼层：提取 fragments + mediaList，供信息栏合并显示
        this.firstPostFragments = post.fragments;
        this.firstPostMediaList = post.mediaList;
        // 部分 PbPage 响应的 thread.author 仅含 uid 缺昵称，从 1 楼作者信息回填以保证顶栏楼主名必显
        if (resolveAuthorDisplayName(this.threadAuthor, '').length === 0
          && resolveAuthorDisplayName(post.author, '').length > 0) {
          this.threadAuthor = post.author;
          if (this.threadAuthorUid <= 0 && post.author.uid > 0) {
            this.threadAuthorUid = post.author.uid;
          }
        }
      } else {
        filteredList.push(post);
      }
    }
    // #93 fallback：floor==1 不在当前页（DESC/onlyAuthor/跳转非首页）时，
    // firstPostFragments 为空，信息栏只显示标题不显示正文（用户反馈"标题和帖子内容分开"）
    // 用 result.thread.content 纯文本构造 TEXT fragment 兜底，保证正文不丢
    if (this.firstPostFragments.length === 0 && result.thread.content.length > 0) {
      const fallbackFrag: ContentFragment = new ContentFragment();
      fallbackFrag.type = ContentFragmentType.TEXT;
      fallbackFrag.text = result.thread.content;
      this.firstPostFragments = [fallbackFrag];
    }
    return filteredList;
  }

  /**
   * #72 加载上一页（对齐 Android ThreadViewModel.LoadPrevious）
   * 请求 pn = currentPageMin - 1，传 back=true + lastPostId（当前列表首条 pid）
   * 结果前置插入到 dataList 头部，更新 currentPageMin
   * @returns 是否加载成功（失败时 error 已写入 state.error）
   */
  async loadPrevious(): Promise<boolean> {
    if (this.isLoadingPrevious || this.state.isLoading || this.state.isRefreshing) {
      return false;
    }
    if (this.currentPageMin <= 1 || !this.hasPrev) {
      return false;
    }
    this.isLoadingPrevious = true;
    this.state.error = '';
    try {
      const prevPage: number = this.currentPageMin - 1;
      // 锚点 pid：当前列表首条 post 的 pid（对齐 Android postId = data.first().post.id）
      const firstPost: PostInfo | undefined = this.paginationState.dataList[0];
      const lastPostId: number = firstPost !== undefined ? firstPost.pid : 0;
      const result = await TiebaAPI.getPrevPosts(
        this.tid, prevPage, this.onlyAuthor, this.sort, lastPostId
      );
      // 过滤掉 floor==1（楼主楼层，已在列表中显示）和已存在的 pid（避免重复）
      const existingPids: Set<number> = new Set<number>();
      for (let i = 0; i < this.paginationState.dataList.length; i++) {
        existingPids.add(this.paginationState.dataList[i].pid);
      }
      const newPosts: PostInfo[] = [];
      for (let i = 0; i < result.posts.list.length; i++) {
        const p: PostInfo = result.posts.list[i];
        if (p.floor !== FIRST_FLOOR_NUMBER && !existingPids.has(p.pid)) {
          newPosts.push(p);
        }
      }
      // 前置插入：newPosts + oldDataList
      this.paginationState.dataList = newPosts.concat(this.paginationState.dataList);
      this.currentPageMin = prevPage;
      this.hasPrev = result.posts.hasPrev;
      this.totalPage = result.posts.totalPage;
      this.lastPrevList = newPosts;
      this.lastOpIsRefresh = false;
      return true;
    } catch (err) {
      const error = err as Error;
      Logger.error(TAG, `[ThreadViewModel] loadPrevious failed: ${error.message}`);
      this.state.error = error.message || '加载上一页失败';
      return false;
    } finally {
      this.isLoadingPrevious = false;
    }
  }

  /**
   * #72 跳转到指定页码（对齐 Android ThreadUiIntent.Load）
   * 整页替换 dataList，重置 currentPageMin/currentPageMax
   * @param page 目标页码
   * @returns 是否跳转成功
   */
  async jumpToPage(page: number): Promise<boolean> {
    if (this.state.isLoading || this.state.isRefreshing) {
      return false;
    }
    if (page < 1 || (this.totalPage > 0 && page > this.totalPage)) {
      return false;
    }
    this.state.isLoading = true;
    this.state.error = '';
    try {
      const result = await TiebaAPI.getPosts({
        threadId: this.tid,
        page: page,
        onlyAuthor: this.onlyAuthor,
        sort: this.sort
      });
      this.updateThreadInfo(result);
      // floor==1 过滤 + fallback 构造（对齐 fetchData 逻辑）
      const filteredList: PostInfo[] = this.filterFirstPostAndBuildFallback(result);
      this.paginationState.dataList = filteredList;
      this.paginationState.hasMore = result.posts.hasMore;
      this.paginationState.currentPage = page + 1;
      this.hasPrev = result.posts.hasPrev;
      this.totalPage = result.posts.totalPage;
      this.currentPageMin = result.posts.currentPage;
      this.currentPageMax = result.posts.currentPage;
      this.lastFetchList = result.posts.list;
      this.lastOpIsRefresh = true;
      return true;
    } catch (err) {
      const error = err as Error;
      Logger.error(TAG, `[ThreadViewModel] jumpToPage failed: ${error.message}`);
      this.state.error = error.message || '跳转失败';
      return false;
    } finally {
      this.state.isLoading = false;
    }
  }
}

/**
 * 楼层卡片（issue #31 拆为独立 @ComponentV2）
 * PostInfo 已 @ObservedV2 + @Trace，用 @Require @Param 引用 dataSource 内部对象，
 * 修改 post.isAgreed/agreeNum 等字段会自动局部刷新，无需 slice() 触发重建
 * A11 GlobalReuse：加 @ReusableV2，长列表滚动时复用减少创建/销毁开销（无 @Local 字段，无需 aboutToReuse）
 */
@ReusableV2
@ComponentV2
struct PostItem {
  @Require @Param post: PostInfo;
  // 是否为楼主楼层（用 post.author.uid === thread.author.uid 判断，对齐原 APP，分页后仍正确）
  @Param isAuthor: boolean = false;
  // 主题帖楼主 uid（用于楼中楼预览内标记楼主发言）
  @Param threadAuthorUid: number = 0;
  // 当前是否正在按本楼层作者筛选（"只看 TA"）
  @Param isFilteredAuthor: boolean = false;
  // #72 沉浸模式（纯净阅读）：隐藏头像区，仅显示内容+操作按钮
  @Param immersiveMode: boolean = false;
  // #79 图片加载策略：由父组件从 AppStorageV2 传入
  @Param imageLoadType: number = 0;
  @Param isWifi: boolean = false;
  @Event onAgreeClick?: (post: PostInfo) => void;
  @Event onDisagreeClick?: (post: PostInfo) => void;
  @Event onCommentClick?: () => void;
  /** 直接回复此楼层（打开 ReplyBox，无需先跳转楼中楼列表） */
  @Event onReplyClick?: (post: PostInfo) => void;
  // 点击作者区域（头像/名字）回调，跳转用户主页
  @Event onAuthorClick?: () => void;
  // #71 点击 @用户 回调，跳转被@用户的主页（uid + 昵称）
  @Event onAtClick?: (uid: number, name: string) => void;
  /** 点击富文本链接（走 SafeLinkUtil 协议白名单校验与确认） */
  @Event onLinkClick?: (link: string) => void;
  /** "只看 TA" / "查看全部作者" 切换回调 */
  @Event onFilterAuthorClick?: (uid: number, name: string) => void;
  /** 复制帖子/楼层链接回调 */
  @Event onCopyLinkClick?: (post: PostInfo) => void;
  // P1 性能优化：themeState 从父组件传入，避免每个 PostItem 实例都 connectTheme()
  @Require @Param themeState: ThemeState;
  @Param commentPreviewEnabled: boolean = true;

  /** 手动折叠此楼层（借鉴 Reddit 折叠水楼/长回复） */
  @Local isCollapsed: boolean = false;
  /** 长评论是否已展开全文 */
  @Local isContentExpanded: boolean = false;
  /** 点赞/点踩矢量图标弹跳动效计数器 */
  @Local agreeTrigger: number = 0;
  @Local disagreeTrigger: number = 0;

  @Computed
  get displayAuthorName(): string {
    return resolveAuthorDisplayName(this.post.author);
  }

  @Computed
  get normalizedFloor(): number {
    return normalizeFloorNumber(this.post.floor);
  }

  @Computed
  get subPostPreviewList(): SubPostInfo[] {
    return sortSubPostPreviews(this.post.subPostList, SUB_POST_PREVIEW_MAX);
  }

  @Computed
  get videoFragments(): ContentFragment[] {
    return extractVideoFragments(this.post.fragments);
  }

  @Computed
  get isLongComment(): boolean {
    return shouldCollapseLongComment(this.post.content);
  }

  @Computed
  get isHot(): boolean {
    return isHotComment(this.post.agreeNum, this.post.disagreeNum);
  }

  aboutToReuse(params: Record<string, Object>): void {
    // 复用时必须重置全部本地 UI 态，避免上一楼层折叠/展开或动效状态残留
    this.isCollapsed = false;
    this.isContentExpanded = false;
    this.agreeTrigger = 0;
    this.disagreeTrigger = 0;
  }

  // Toast 提示 helper（API 12+ 推荐用 UIContext.getPromptAction() 替代全局 promptAction）
  private showToast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message });
    } catch (err) {
      Logger.warn(TAG, `[PostItem] showToast failed: ${(err as Error).message}`);
    }
  }

  private copyPostText(): void {
    const text: string = extractCopyableCommentText(this.post.fragments, this.post.content);
    if (text.length === 0) {
      this.showToast(getResourceString($r('app.string.copy_failed')));
      return;
    }
    copyTextToClipboard(text).then((ok: boolean) => {
      this.showToast(getResourceString(ok ? $r('app.string.copied_to_clipboard') : $r('app.string.copy_failed')));
    });
  }

  private toggleCollapsed(): void {
    VibratorUtil.light();
    this.getUIContext()?.animateTo({ duration: 200, curve: Curve.EaseInOut }, () => {
      this.isCollapsed = !this.isCollapsed;
    });
  }

  private toggleContentExpanded(): void {
    this.getUIContext()?.animateTo({ duration: 200, curve: Curve.EaseInOut }, () => {
      this.isContentExpanded = !this.isContentExpanded;
    });
  }

  private buildMoreMenuItems(): MenuElement[] {
    const items: MenuElement[] = [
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
          this.copyPostText();
        }
      }
    ];
    if (this.post.author.uid > 0 && this.onFilterAuthorClick) {
      items.push({
        value: getResourceString(
          this.isFilteredAuthor
            ? $r('app.string.comment_action_show_all_authors')
            : $r('app.string.comment_action_only_this_author')
        ),
        action: () => {
          if (this.onFilterAuthorClick) {
            this.onFilterAuthorClick(this.post.author.uid, this.displayAuthorName);
          }
        }
      });
    }
    items.push({
      value: getResourceString(
        this.isCollapsed
          ? $r('app.string.comment_action_expand')
          : $r('app.string.comment_action_collapse')
      ),
      action: () => {
        this.toggleCollapsed();
      }
    });
    if (this.onCopyLinkClick) {
      items.push({
        value: getResourceString($r('app.string.comment_action_copy_link')),
        action: () => {
          if (this.onCopyLinkClick) {
            this.onCopyLinkClick(this.post);
          }
        }
      });
    }
    return items;
  }

  @Builder
  MediaImage(index: number, isSingle: boolean) {
    // #79 接入图片加载策略：shouldLoad=false 时返回空串，Image 组件显示 alt 占位图
    Image(getMediaImageUrl(
      this.post.mediaList[index].thumbnail,
      this.post.mediaList[index].url,
      this.imageLoadType,
      this.isWifi
    ))
      .objectFit(ImageFit.Cover)
      .borderRadius(8)
      .backgroundColor($r('app.color.input_background'))
      .alt($r('app.media.startIcon'))
      .width('100%')
      .aspectRatio(isSingle ? 4 / 3 : 1)
      // A5 图片优化：帖子媒体图场景
      .syncLoad(false)
      .interpolation(ImageInterpolation.High)
      .autoResize(true)
      .onError(() => { /* 帖子媒体图加载失败静默处理 */ })
      // #92 HitTestMode.Transparent：让触控穿透到父 List，避免 fling 期间碰到图片导致触控丢失
      .hitTestBehavior(HitTestMode.Transparent)
      // #132 共享元素转场：源端 Image 绑定 shareId，与模态目标端 Image 配对
      // 必须配合 .transition() 使用，否则转场不触发且 Image 不显示
      .geometryTransition(`post_${this.post.tid}_${this.post.pid}_${index}`, { follow: true })
      .transition(TransitionEffect.OPACITY.animation({ duration: 350, curve: Curve.Friction }))
      .onClick(() => {
        this.openPostImageViewer(index);
      })
  }

  /**
   * #132 打开图片查看器（PostItem 楼层图片共享元素转场）
   * shareId 用 tid+pid+index 确保同一帖子不同楼层图片不冲突
   * 用 RouterUtil.pushWithTransition 跳转，animateTo + pushPathByName(false) 禁用系统转场
   */
  private openPostImageViewer(index: number): void {
    const urls: string[] = this.post.mediaList.map((m: MediaInfo) => m.url);
    const shareId: string = `post_${this.post.tid}_${this.post.pid}_${index}`;
    RouterUtil.pushWithTransition(
      RouterUtil.ROUTE_IMAGE_VIEWER_PAGE,
      new ImageViewerNavParams(urls, index, shareId),
      this.getUIContext()
    );
  }

  /**
   * #252 "查看全部 N 条回复 ›" 按钮 Builder
   */
  @Builder
  ViewAllSubPostsBuilder(marginTop: number, withPillStyle: boolean) {
    Row({ space: 2 }) {
      Text($r('app.string.view_all_sub_posts', this.post.replyNum))
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.themeState.accentText)
      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize(12)
        .fontColor([this.themeState.accentText])
    }
    .alignItems(VerticalAlign.Center)
    .margin({ top: marginTop })
    .padding(withPillStyle ? { left: 10, right: 10, top: 6, bottom: 6 } : { top: 4, bottom: 2 })
    .backgroundColor(withPillStyle ? $r('app.color.comment_surface') : Color.Transparent)
    .borderRadius(withPillStyle ? RADIUS_PILL : 0)
    .hitTestBehavior(HitTestMode.Block)
    .onClick(() => {
      if (this.onCommentClick) {
        this.onCommentClick();
      }
    })
  }

  build() {
    Column() {
      // #72 沉浸模式隐藏头像区（对齐 Android ThreadPage immersiveMode 逻辑）
      if (!this.immersiveMode) {
        Row() {
          // 左侧：头像 + 昵称/身份徽章/时间（整块点击跳作者主页）
          Row() {
            Image(getAvatarImageUrl(this.post.author.avatar, this.imageLoadType, this.isWifi))
              .width(36)
              .height(36)
              .borderRadius(18)
              .objectFit(ImageFit.Cover)
              .backgroundColor($r('app.color.input_background'))
              .alt($r('app.media.startIcon'))
              .border(this.isAuthor ? { width: 1.5, color: this.themeState.accentText } : { width: 0 })
              .syncLoad(false)
              .interpolation(ImageInterpolation.Low)
              .onError(() => { /* 头像加载失败静默处理 */ })
              .hitTestBehavior(HitTestMode.Transparent)

            Column() {
              Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center }) {
                Text(this.displayAuthorName)
                  .fontSize(14)
                  .fontColor($r('app.color.text_primary'))
                  .fontWeight(600)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .margin({ right: 6, top: 1, bottom: 1 })

                AuthorBadgesRow({
                  isAuthor: this.isAuthor,
                  isBawu: this.post.author.isBawu,
                  level: this.post.author.level,
                  isHot: this.isHot,
                  themeState: this.themeState
                })
              }

              Text(formatRelativeTime(this.post.createTime))
                .fontSize(12)
                .fontColor($r('app.color.text_caption'))
                .margin({ top: 2 })
            }
            .alignItems(HorizontalAlign.Start)
            .margin({ left: 10 })
            .layoutWeight(1)
          }
          .layoutWeight(1)
          .alignItems(VerticalAlign.Center)
          .hitTestBehavior(HitTestMode.Transparent)
          .onClick(() => {
            if (this.onAuthorClick) {
              this.onAuthorClick();
            }
          })

          // 右侧：1-based 楼层号胶囊 + 原生更多菜单入口
          Row({ space: 4 }) {
            if (this.normalizedFloor > 0) {
              Text($r('app.string.floor_label', this.normalizedFloor))
                .fontSize(11)
                .minFontSize(9)
                .maxFontSize(11)
                .maxLines(1)
                .flexShrink(0)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text_caption'))
                .padding({ left: 7, right: 7, top: 2, bottom: 2 })
                .backgroundColor($r('app.color.comment_surface'))
                .borderRadius(RADIUS_PILL)
            }

            Row() {
              Image($r('app.media.ic_more'))
                .width(16)
                .height(16)
                .fillColor($r('app.color.text_caption'))
                .syncLoad(true)
                .interpolation(ImageInterpolation.Low)
                .hitTestBehavior(HitTestMode.Transparent)
            }
            .width(30)
            .height(30)
            .borderRadius(15)
            .justifyContent(FlexAlign.Center)
            .alignItems(VerticalAlign.Center)
            .hitTestBehavior(HitTestMode.Block)
            .bindMenu(this.buildMoreMenuItems(), { placement: Placement.BottomRight })
          }
          .alignItems(VerticalAlign.Center)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      } else {
        // 沉浸模式下显示修正后的 1-based 楼层号与时间
        Text(this.normalizedFloor > 0
          ? getResourceString($r('app.string.floor_time_label', this.normalizedFloor, formatRelativeTime(this.post.createTime)))
          : formatRelativeTime(this.post.createTime))
          .fontSize(12)
          .fontColor($r('app.color.text_caption'))
          .margin({ bottom: 6 })
      }

      if (this.isCollapsed) {
        // 折叠态单行提示（单击恢复展开）
        Row({ space: 6 }) {
          Text($r('app.string.comment_collapsed_hint'))
            .fontSize(12.5)
            .fontColor($r('app.color.text_secondary'))
        }
        .width('100%')
        .padding({ left: 10, right: 10, top: 8, bottom: 8 })
        .margin({ top: 8 })
        .backgroundColor($r('app.color.comment_surface'))
        .borderRadius(RADIUS_SM)
        .hitTestBehavior(HitTestMode.Block)
        .onClick(() => {
          this.toggleCollapsed();
        })
      } else {
        // 共享富文本组件（统一处理表情 CDN、安全外链与 BiDi/刷屏净化）
        Column() {
          RichContentText({
            fragments: this.post.fragments,
            fallbackText: this.post.content,
            themeState: this.themeState,
            fontSize: 15,
            lineHeight: 24,
            textColor: $r('app.color.text_primary'),
            emojiSize: 20,
            maxLines: (this.isLongComment && !this.isContentExpanded) ? LONG_COMMENT_COLLAPSED_LINES : 0,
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

          // 长评论一键展开/收起（防止复制粘贴万字长文霸屏）
          if (this.isLongComment) {
            Text(this.isContentExpanded
              ? $r('app.string.comment_collapse_full')
              : $r('app.string.comment_expand_full'))
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.themeState.accentText)
              .margin({ top: 6 })
              .padding({ top: 2, bottom: 2 })
              .hitTestBehavior(HitTestMode.Block)
              .onClick(() => {
                this.toggleContentExpanded();
              })
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .margin({ top: 10 })

      if (this.post.mediaList.length > 0) {
        // 2 列 grid 布局（对齐原型 floor-images），单图全宽 4:3，多图 1:1
        Flex({ direction: FlexDirection.Row, wrap: FlexWrap.Wrap }) {
          ForEach(this.post.mediaList, (media: MediaInfo, index: number) => {
            Row() {
              this.MediaImage(index, this.post.mediaList.length === 1)
            }
            .width(this.post.mediaList.length === 1 ? '100%' : '48%')
            .margin({ right: index % 2 === 0 && this.post.mediaList.length > 1 ? '4%' : 0, bottom: 4 })
          }, (media: MediaInfo, idx: number) => `${media.url}_${idx}`)
        }
        .width('100%')
        .margin({ top: 10 })
      }

        // #151 视频碎片渲染（走 @Computed 缓存列表，无视频时 0 开销跳过）
        if (this.videoFragments.length > 0) {
          ForEach(this.videoFragments, (frag: ContentFragment, idx: number) => {
            VideoCoverPlaceholder({
              videoUrl: frag.videoUrl,
              coverUrl: frag.coverUrl,
              videoWidth: frag.videoWidth,
              videoHeight: frag.videoHeight,
              imageLoadType: this.imageLoadType,
              isWifi: this.isWifi,
              themeState: this.themeState
            })
              .margin({ top: 10 })
          }, (frag: ContentFragment, idx: number) => `video_${idx}_${frag.videoUrl}`)
        }

        // #252 楼中楼预览区：语义底色 + 0.5vp 发丝描边 + 左侧导引线 + 富文本高对比度色阶
        if (this.post.replyNum > 0) {
          if (this.commentPreviewEnabled && this.subPostPreviewList.length > 0) {
            Column() {
              Column({ space: 6 }) {
                ForEach(this.subPostPreviewList, (subPost: SubPostInfo, index: number) => {
                  SubPostPreviewLine({
                    subPost: subPost,
                    themeState: this.themeState,
                    isThreadAuthor: subPost.author.uid > 0 && subPost.author.uid === this.threadAuthorUid,
                    maxLines: 3,
                    onLineClick: () => {
                      if (this.onCommentClick) {
                        this.onCommentClick();
                      }
                    }
                  })
                }, (subPost: SubPostInfo, index: number) => `subpost_${index}_${subPost.spid}`)

                if (this.post.replyNum > this.subPostPreviewList.length) {
                  this.ViewAllSubPostsBuilder(2, false)
                }
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
              .padding({ left: 10 })
              .border({
                width: { left: 2.5 },
                color: $r('app.color.comment_accent_bar')
              })
            }
            .width('100%')
            .borderRadius(RADIUS_SM)
            .backgroundColor($r('app.color.comment_surface'))
            .border({ width: BORDER_HAIRLINE, color: $r('app.color.comment_surface_border') })
            .padding({ left: 10, right: 12, top: 10, bottom: 10 })
            .margin({ top: 10 })
          } else {
            this.ViewAllSubPostsBuilder(10, true)
          }
        }

        // 底部交互操作栏：原生 SymbolGlyph + 弹跳动效 + 快捷回复此楼
        Row() {
          Row({ space: 4 }) {
            SymbolGlyph(this.post.isAgreed ? $r('sys.symbol.hand_thumbsup_fill') : $r('sys.symbol.hand_thumbsup'))
              .fontSize(16)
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
          .padding({ left: 0, right: 10, top: 8, bottom: 4 })
          .alignItems(VerticalAlign.Center)
          .hitTestBehavior(HitTestMode.Block)
          .onClick(() => {
            if (!this.post.isAgreed) {
              this.agreeTrigger++;
            }
            if (this.onAgreeClick) {
              this.onAgreeClick(this.post);
            }
          })

          Row({ space: 4 }) {
            SymbolGlyph(this.post.isDisagreed ? $r('sys.symbol.hand_thumbsdown_fill') : $r('sys.symbol.hand_thumbsdown'))
              .fontSize(16)
              .fontColor([this.post.isDisagreed ? $r('app.color.error') : $r('app.color.text_caption')])
              .symbolEffect(new BounceSymbolEffect(EffectScope.WHOLE, EffectDirection.UP), this.disagreeTrigger)
              .hitTestBehavior(HitTestMode.Transparent)
            if (this.post.disagreeNum > 0) {
              Text(formatCount(this.post.disagreeNum))
                .fontSize(12)
                .fontWeight(this.post.isDisagreed ? FontWeight.Medium : FontWeight.Normal)
                .fontColor(this.post.isDisagreed ? $r('app.color.error') : $r('app.color.text_caption'))
                .hitTestBehavior(HitTestMode.Transparent)
            }
          }
          .padding({ left: 4, right: 10, top: 8, bottom: 4 })
          .margin({ left: 12 })
          .alignItems(VerticalAlign.Center)
          .hitTestBehavior(HitTestMode.Block)
          .onClick(() => {
            if (!this.post.isDisagreed) {
              this.disagreeTrigger++;
            }
            if (this.onDisagreeClick) {
              this.onDisagreeClick(this.post);
            }
          })

          Row({ space: 4 }) {
            SymbolGlyph($r('sys.symbol.ellipsis_message'))
              .fontSize(16)
              .fontColor([$r('app.color.text_caption')])
              .hitTestBehavior(HitTestMode.Transparent)
            if (this.post.replyNum > 0) {
              Text(formatCount(this.post.replyNum))
                .fontSize(12)
                .fontColor($r('app.color.text_caption'))
                .hitTestBehavior(HitTestMode.Transparent)
            }
          }
          .padding({ left: 4, right: 10, top: 8, bottom: 4 })
          .margin({ left: 12 })
          .alignItems(VerticalAlign.Center)
          .hitTestBehavior(HitTestMode.Block)
          .onClick(() => {
            if (this.onCommentClick) {
              this.onCommentClick();
            }
          })

          Blank()

          // 一键快捷回复此楼（无需先跳楼中楼页面）
          Row({ space: 3 }) {
            Image($r('app.media.ic_chat_bubble'))
              .width(13)
              .height(13)
              .fillColor($r('app.color.text_secondary'))
              .syncLoad(true)
              .interpolation(ImageInterpolation.Low)
              .hitTestBehavior(HitTestMode.Transparent)
            Text($r('app.string.reply_button_label'))
              .fontSize(12)
              .maxLines(1)
              .flexShrink(0)
              .fontColor($r('app.color.text_secondary'))
              .hitTestBehavior(HitTestMode.Transparent)
          }
          .padding({ left: 8, right: 2, top: 8, bottom: 4 })
          .alignItems(VerticalAlign.Center)
          .hitTestBehavior(HitTestMode.Block)
          .onClick(() => {
            if (this.onReplyClick) {
              this.onReplyClick(this.post);
            }
          })
        }
        .width('100%')
        .margin({ top: 4 })
        .alignItems(VerticalAlign.Center)
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 14, bottom: 12 })
    .backgroundColor($r('app.color.card_background'))
    .borderRadius(RADIUS_CARD)
    .border({ width: BORDER_HAIRLINE, color: $r('app.color.divider') })
    .alignItems(HorizontalAlign.Start)
    .transition(TransitionEffect.OPACITY
      .combine(TransitionEffect.translate({ y: 20 }))
      .animation({ duration: 300, curve: Curve.EaseOut }))
    .renderGroup(true)
  }
}

// #163 [A4-S3] Navigation 路由表 @Builder：供 router_map.json 的 buildFunction 引用
@Builder
export function ThreadPageBuilder() {
  ThreadPage()
}

@ComponentV2
export struct ThreadPage {
  private viewModel: ThreadViewModel = new ThreadViewModel();
  private dataSource: CommonDataSource<PostInfo> = new CommonDataSource<PostInfo>();
  // #72 Scroller 用于跳转楼层后滚动到列表顶部 + #163 bindToScrollable 标题栏滚动模糊
  private scroller: Scroller = new Scroller();
  // #72 跳转楼层对话框控制器
  private jumpPageDialogController: CustomDialogController | null = null;
  // loadPreviousPage 中 setTimeout 句柄，aboutToDisappear 时清理避免页面销毁后回调报错
  private scrollTimer: number = -1;
  // #84 handleThreadShare 防抖锁，避免重复点击触发多个分享面板
  private isSharing: boolean = false;
  // 组件是否已销毁标志位：aboutToDisappear 置 true，所有 async 任务完成后检查，
  // 避免页面销毁后修改 @Local 触发警告或操作已销毁的 dataSource
  private isDestroyed: boolean = false;

  @Local tid: number = 0;
  @Local postCount: number = 0;
  @Local isLoading: boolean = false;
  @Local isRefreshing: boolean = false;
  @Local hasMore: boolean = true;
  @Local errorMessage: string = '';
  @Local threadTitle: string = '';
  @Local threadReplyNum: number = 0;
  @Local threadAuthorUid: number = 0;
  @Local threadAuthor: UserInfo = new UserInfo();
  @Local threadAgreeNum: number = 0;
  @Local threadIsAgreed: boolean = false;
  @Local threadAgreeTrigger: number = 0;
  @Local isFavorited: boolean = false;
  @Local isProcessingFavorite: boolean = false;
  @Local isProcessingAgree: boolean = false;
  @Local threadForumName: string = '';
  @Local forumId: number = 0;
  @Local threadViewNum: number = 0;
  @Local threadCreateTime: number = 0;
  @Local replyText: string = '';
  // #70 只看楼主 + 回复排序（持久化 sort 偏好到 AppStorage）
  @Local onlyAuthorMode: boolean = false;
  @Local sortOrder: number = 0;
  // 贴内「只看 TA」作者筛选（本地即时筛选已加载楼层，0=不筛选）
  @Local filterAuthorUid: number = 0;
  @Local filterAuthorName: string = '';
  // 深楼浏览回顶浮标显隐（首可见索引 >= 3 时柔和显现）
  @Local showBackToTop: boolean = false;
  // 楼主楼层预提取的视频碎片（避免每次 build 遍历全部 fragments）
  @Local firstPostVideoFragments: ContentFragment[] = [];
  // #72 加载上一页 + 跳转楼层 + 沉浸模式
  @Local hasPrev: boolean = false;        // 是否有上一页（控制"加载上一页"按钮显示）
  @Local isLoadingPrevious: boolean = false;
  @Local totalPage: number = 1;           // 总页数（跳转楼层校验用）
  @Local currentPageMax: number = 1;      // 当前最大页码（跳转楼层提示用）
  @Local isImmersiveMode: boolean = false; // 沉浸模式（纯净阅读，隐藏顶部栏/底部栏/头像区）
  // 状态栏高度（vp），沉浸式避让状态栏，默认 36，aboutToAppear 动态获取
  @Local statusBarHeight: number = 36;
  // 内嵌底部回复浮层：showReplySheet 控制显隐，replyTarget 持有回复目标参数，replyMentionCandidates 为快捷 @ 列表
  @Local showReplySheet: boolean = false;
  @Local replyTarget: ReplyTarget = new ReplyTarget();
  @Local replyMentionCandidates: MentionCandidate[] = [];
  // 楼主楼层（floor==1）的正文 fragments 和图片 mediaList（信息栏合并显示用）
  // 从 viewModel.firstPostFragments/firstPostMediaList 同步，避免标题与内容分开
  @Local firstPostFragments: ContentFragment[] = [];
  @Local firstPostMediaList: MediaInfo[] = [];
  // #79 图片加载策略：通过 AppStorageV2 共享，SettingsPage 修改后自动响应
  @Local imageLoadTypeState: ImageLoadTypeState = connectImageLoadType();
  @Local isWifiState: IsWifiState = connectIsWifi();
  @Local themeState: ThemeState = connectTheme();
  @Local threadFloatingBarState: ThreadFloatingBarState = connectThreadFloatingBar();
  @Local commentPreviewState: ThreadCommentPreviewState = connectThreadCommentPreview();
  // #201 沉浸光感材质强度档位（与 MainPage 共享，SettingsPage 修改后自动响应）
  @Local materialLevelState: MaterialLevelState = connectMaterialLevel();
  // HdsTabs 控制器（悬浮底栏模式：HdsTabs + 单 TabContent + 单 tabBar builder，共享外层 systemMaterialEffect 沉浸光感）
  private hdsTabController: HdsTabsController = new HdsTabsController();
  // 吧头像 URL（titleBar stackBuilder 显示，当前默认空串用首字母 fallback，后续可扩展路由参数传入）
  @Local forumAvatar: string = '';
  // 是否已查询过吧头像（避免每次 loadPosts 都发请求），首次拿到 forumName 后查询一次
  private hasCheckedForumAvatar: boolean = false;

  // Toast 提示 helper（API 12+ 推荐用 UIContext.getPromptAction() 替代全局 promptAction）
  private showToast(message: string): void {
    this.getUIContext().getPromptAction().showToast({ message });
  }

  async aboutToAppear() {
    // #203 注入 DataSource 与数据落地监听，保障内存压力自动重载后 dataSource 闭环回填
    this.viewModel.setDataSource(this.dataSource);
    this.viewModel.setDataReadyListener((_isRefresh: boolean) => {
      if (!this.isDestroyed) {
        this.syncState();
      }
    });
    // #163 路由迁移：router.getParams() → NavPathStack.getParamByName()
    // NavPathStack.getParamByName 返回所有同名页面参数数组，取最后一个（栈顶=当前页面）
    // SDK 返回 Array<unknown>，ArkTS 不支持 unknown，用 as Object[] 断言
    // 注意：参数读取必须在任何 await 之前，避免 await 挂起期间其他代码用默认 tid=0 发请求
    // （对齐 ForumPage 的正确做法，修复 350004 首次失败 bug）
    const paramsStack: Object[] = RouterUtil.getStack().getParamByName(RouterUtil.ROUTE_THREAD_PAGE) as Object[];
    if (paramsStack && paramsStack.length > 0) {
      const params = paramsStack[paramsStack.length - 1] as ThreadNavParams;
      if (params && params.tid) {
        const parsedTid: number = Number(params.tid);
        // NaN 校验：Number('abc') 返回 NaN，NaN 与任何数比较都为 false
        // 不校验会导致 viewModel.setTid(NaN) 后 API 请求带 NaN tid，服务端返回错误或空数据
        if (!Number.isNaN(parsedTid) && parsedTid > 0) {
          this.tid = parsedTid;
          this.viewModel.setTid(this.tid);
          // #109 A1 AppLinking：通过外部链接 see_lz=1 拉起时启用只看楼主模式
          // 对齐 Android 原版 onCopyLinkClick 行为：https://tieba.baidu.com/p/{tid}?see_lz=1
          if (params.seeLz === true) {
            this.onlyAuthorMode = true;
            this.viewModel.setOnlyAuthor(true);
          }
        } else {
          Logger.error(TAG, `[ThreadPage] invalid tid from params: ${params.tid}`);
          this.errorMessage = getResourceString($r('app.string.error_invalid_params'));
        }
      }
    }
    // #70 从 AppStorage 读取排序偏好（key: thread_default_sort，默认 0=正序）
    const savedSort = AppStorage.get<number>('thread_default_sort');
    if (savedSort !== null && savedSort !== undefined) {
      this.sortOrder = savedSort;
      this.viewModel.setSort(savedSort);
    }
    if (this.tid > 0) {
      this.loadPosts(true).catch((err: Error) => {
        Logger.error(TAG, `[ThreadPage] loadPosts failed: ${err.message}`);
      });
    }
    // 获取状态栏高度（沉浸式避让状态栏，对齐 HomePage/MessagePage 等页面做法）
    // 失败不阻塞后续加载，保留默认值 36
    // 放在参数读取+loadPosts 之后，避免 await 挂起期间参数未就绪
    try {
      this.statusBarHeight = await getStatusBarHeight(this.getUIContext());
    } catch (err) {
      Logger.error(TAG, `[ThreadPage] getStatusBarHeight failed: ${(err as Error).message}`);
    }
    // #API26 注册碰一碰分享：进入帖子页后，用户可与另一台鸿蒙设备轻碰分享本帖
    // 数据在轻碰触发时现算（复用 buildThreadShareData），tid 未就绪时返回 null 引导用户
    registerKnockShare((): systemShare.SharedData | null => this.buildKnockShareData());
  }

  async loadPosts(isRefresh: boolean = false): Promise<void> {
    // 守卫：tid 未就绪时不发请求，避免 350004（对齐 aboutToAppear 参数读取前置的修复）
    if (this.viewModel.getTid() <= 0) {
      Logger.warn(TAG, `[ThreadPage] loadPosts skipped: tid not ready (tid=${this.viewModel.getTid()})`);
      return;
    }
    await this.viewModel.loadData(isRefresh);
    // 页面可能在 await 期间销毁，检查标志位避免修改已销毁组件的 @State
    if (this.isDestroyed) {
      return;
    }
    this.syncState();
    if (this.forumAvatar.length === 0 && !this.hasCheckedForumAvatar && this.threadForumName.length > 0) {
      this.hasCheckedForumAvatar = true;
      this.checkForumAvatar().catch((err: Error) => {
        Logger.error(TAG, `[ThreadPage] checkForumAvatar failed: ${err.message}`);
      });
    }
  }

  /**
   * 查询吧头像
   * 1. 先调 getFollowForums 查询关注列表，匹配 threadForumName 取 avatar（已关注的吧）
   * 2. 未关注吧不在关注列表中，回退到 searchForum(threadForumName) 按吧名搜索取 exactMatch.avatar
   * 3. 两种方式都失败则保持空串，用首字母 fallback
   * 查询失败不阻塞，保持默认空串
   */
  private async checkForumAvatar(): Promise<void> {
    try {
      // 1. 先查关注列表（已关注的吧）
      const result: PageData<SelfFollowForum> = await TiebaAPI.getFollowForums(1, 100);
      if (this.isDestroyed) return;
      for (let i = 0; i < result.list.length; i++) {
        if (result.list[i].fname === this.threadForumName) {
          if (result.list[i].avatar.length > 0) {
            this.forumAvatar = result.list[i].avatar;
          }
          return;
        }
      }
      // 2. 未关注吧回退到 searchForum 按吧名搜索
      const searchResult = await TiebaAPI.searchForum(this.threadForumName);
      if (this.isDestroyed) return;
      if (searchResult.hasExactMatch && searchResult.exactMatch.avatar.length > 0) {
        this.forumAvatar = searchResult.exactMatch.avatar;
      }
    } catch (err) {
      Logger.error(TAG, `[ThreadPage] checkForumAvatar failed: ${(err as Error).message}`);
    }
  }

  private applyDisplayedPosts(isRefresh: boolean): void {
    const allPosts: PostInfo[] = this.viewModel.paginationData.dataList;
    if (this.filterAuthorUid > 0) {
      const filtered: PostInfo[] = [];
      for (let i: number = 0; i < allPosts.length; i++) {
        if (allPosts[i].author.uid === this.filterAuthorUid) {
          filtered.push(allPosts[i]);
        }
      }
      this.dataSource.setData(filtered);
    } else if (isRefresh) {
      this.dataSource.setData(allPosts);
    } else {
      this.dataSource.appendData(this.viewModel.lastAddedList);
    }
    this.postCount = this.dataSource.totalCount();
  }

  private syncState(): void {
    const paginationData = this.viewModel.paginationData;
    const loadingState = this.viewModel.loadingState;

    this.applyDisplayedPosts(this.viewModel.lastOpWasRefresh);
    this.hasMore = paginationData.hasMore;
    this.isLoading = loadingState.isLoading;
    this.isRefreshing = loadingState.isRefreshing;
    this.errorMessage = loadingState.error;
    this.threadTitle = this.viewModel.threadTitle;
    this.threadReplyNum = this.viewModel.threadReplyNum;
    this.threadAuthorUid = this.viewModel.threadAuthorUid;
    this.threadAuthor = this.viewModel.threadAuthor;
    if (this.viewModel.lastOpWasRefresh) {
      this.threadAgreeNum = this.viewModel.threadAgreeNum;
      this.threadIsAgreed = this.viewModel.threadIsAgreed;
      this.threadForumName = this.viewModel.threadForumName;
      this.forumAvatar = this.viewModel.forumAvatar;
      this.threadViewNum = this.viewModel.threadViewNum;
      this.threadCreateTime = this.viewModel.threadCreateTime;
    }
    // #72 同步加载上一页/跳转楼层/总页数状态
    this.hasPrev = this.viewModel.hasPrev;
    this.isLoadingPrevious = this.viewModel.isLoadingPrevious;
    this.totalPage = this.viewModel.totalPage;
    this.currentPageMax = this.viewModel.currentPageMax;
    // 同步楼主楼层的 fragments + mediaList + 预提取视频碎片
    this.firstPostFragments = this.viewModel.firstPostFragments;
    this.firstPostMediaList = this.viewModel.firstPostMediaList;
    this.firstPostVideoFragments = extractVideoFragments(this.firstPostFragments);
  }

  onReachEnd(): void {
    if (this.viewModel.canLoadMore()) {
      // onReachEnd 回调不处理 async 返回值，需 catch 避免 unhandled rejection
      this.loadPosts(false).catch((err: Error) => {
        Logger.error(TAG, `[ThreadPage] onReachEnd loadPosts failed: ${err.message}`);
      });
    }
  }

  /**
   * 点赞/取消赞（issue #17，#31 改 LazyForEach）
   * PostInfo 是回复（pid>0），isComment=false
   * tid 用 this.tid（路由参数，必定有效）：post.tid 来自 pb 响应解析，
   * #93 日志曾显示解析失败为 0，thread_id=0 会被服务端拒绝导致点赞失败
   * #90 真正乐观更新（对齐 ThreadInteractionHelper/SubPostsPage）：
   * 先改 UI（用户立即看到反馈）→ await API → 失败回滚到原值
   */
  async handleAgree(post: PostInfo): Promise<void> {
    // 防抖：请求进行中时禁用点击，避免连点导致赞数错乱（3280003 不能重复取消/3280004 操作太频繁）
    if (post.isAgreeing) {
      return;
    }
    post.isAgreeing = true;
    // #121 触感反馈：楼层点赞属于强调交互，触发重震动
    VibratorUtil.heavy();
    // 保存原状态用于失败回滚（对齐原 APP）
    const prevIsAgreed: boolean = post.isAgreed;
    const prevAgreeNum: number = post.agreeNum;
    // 乐观更新：先翻转 UI
    if (post.isAgreed) {
      post.isAgreed = false;
      post.agreeNum = Math.max(0, post.agreeNum - 1);
    } else {
      post.isAgreed = true;
      post.agreeNum += 1;
    }
    try {
      if (prevIsAgreed) {
        await TiebaAPI.unagree(this.tid, post.pid, false, this.forumId);
      } else {
        await TiebaAPI.agree(this.tid, post.pid, false, this.forumId);
      }
      // @ObservedV2 + @Trace + @Require @Param 自动局部刷新，无需 slice()
    } catch (err) {
      // 页面可能在 await 期间销毁，检查标志位避免修改已销毁组件的 @Local
      if (this.isDestroyed) {
        return;
      }
      // 失败回滚到原状态（对齐原 APP，保证 UI 与服务端一致）
      post.isAgreed = prevIsAgreed;
      post.agreeNum = prevAgreeNum;
      this.showToast((err as Error).message || getResourceString($r('app.string.follow_operation_failed')));
    } finally {
      post.isAgreeing = false;
    }
  }

  /**
   * 点踩/取消点踩（issue #17，#31 改 LazyForEach）
   * tid 用 this.tid（同 handleAgree），乐观更新 + 失败回滚（对齐 ThreadInteractionHelper）
   */
  async handleDisagree(post: PostInfo): Promise<void> {
    // 防抖：请求进行中时禁用点击（同 handleAgree）
    if (post.isAgreeing) {
      return;
    }
    post.isAgreeing = true;
    // #121 触感反馈：楼层点踩属于强调交互，触发重震动
    VibratorUtil.heavy();
    // 保存原状态用于失败回滚（对齐原 APP）
    const prevIsDisagreed: boolean = post.isDisagreed;
    const prevDisagreeNum: number = post.disagreeNum;
    // 乐观更新：先翻转 UI
    if (post.isDisagreed) {
      post.isDisagreed = false;
      post.disagreeNum = Math.max(0, post.disagreeNum - 1);
    } else {
      post.isDisagreed = true;
      post.disagreeNum += 1;
    }
    try {
      if (prevIsDisagreed) {
        await TiebaAPI.undisagree(this.tid, post.pid, false, this.forumId);
      } else {
        await TiebaAPI.disagree(this.tid, post.pid, false, this.forumId);
      }
      // @ObservedV2 + @Trace + @Require @Param 自动局部刷新
    } catch (err) {
      // 页面可能在 await 期间销毁，检查标志位避免修改已销毁组件的 @Local
      if (this.isDestroyed) {
        return;
      }
      // 失败回滚到原状态（对齐原 APP，保证 UI 与服务端一致）
      post.isDisagreed = prevIsDisagreed;
      post.disagreeNum = prevDisagreeNum;
      this.showToast((err as Error).message || getResourceString($r('app.string.follow_operation_failed')));
    } finally {
      post.isAgreeing = false;
    }
  }

  /** #73 评论按钮点击：跳转到楼中楼列表页（SubPostsPage），携带楼主 uid 与原楼层上下文 */
  navigateToSubPosts(post: PostInfo): void {
    if (post.pid <= 0) {
      this.showToast(getResourceString($r('app.string.subposts_invalid_params')));
      return;
    }
    RouterUtil.push(RouterUtil.ROUTE_SUB_POSTS_PAGE,
      new SubPostsNavParams(
        this.tid,
        post.pid,
        normalizeFloorNumber(post.floor),
        this.threadAuthorUid,
        post,
        this.viewModel.forumId,
        this.threadForumName
      ));
  }

  /** 安全点击评论区超链接：贴吧站内帖直达，外链弹窗域名确认 */
  private handleLinkClick(link: string): void {
    handleSafeLinkClick(link, this.getUIContext(), (targetTid: number, seeLz: boolean) => {
      RouterUtil.push(RouterUtil.ROUTE_THREAD_PAGE, new ThreadNavParams(targetTid, seeLz));
    });
  }

  /** 复制当前帖子分享链接 */
  private handleCopyPostLink(_post: PostInfo): void {
    if (this.tid <= 0) {
      return;
    }
    const url: string = buildThreadShareUrl(this.tid, this.onlyAuthorMode);
    copyTextToClipboard(url).then((ok: boolean) => {
      if (!this.isDestroyed) {
        this.showToast(getResourceString(ok ? $r('app.string.copied_to_clipboard') : $r('app.string.copy_failed')));
      }
    });
  }

  /** "只看 TA" 切换：本地即时过滤当前已加载楼层 */
  private toggleFilterAuthor(uid: number, name: string): void {
    if (uid <= 0) {
      return;
    }
    VibratorUtil.light();
    if (this.filterAuthorUid === uid) {
      this.clearAuthorFilter();
      return;
    }
    this.filterAuthorUid = uid;
    this.filterAuthorName = name;
    this.applyDisplayedPosts(true);
    this.scrollToTopSoon();
  }

  /** 清除"只看 TA"筛选并恢复全部楼层 */
  private clearAuthorFilter(): void {
    if (this.filterAuthorUid === 0) {
      return;
    }
    this.filterAuthorUid = 0;
    this.filterAuthorName = '';
    this.applyDisplayedPosts(true);
  }

  /** 悬浮底栏评论按钮：在「评论区开头」与「帖子顶部」间智能切换 */
  private jumpToCommentsOrTop(): void {
    VibratorUtil.light();
    if (this.showBackToTop) {
      this.scroller.scrollToIndex(0, true);
    } else {
      this.scroller.scrollToIndex(1, true);
    }
  }

  /** 收集当前帖子的快捷 @ 候选人（楼主置顶 + 已加载楼层作者去重） */
  private collectMentionCandidates(): MentionCandidate[] {
    const authors: UserInfo[] = [];
    const posts: PostInfo[] = this.viewModel.paginationData.dataList;
    for (let i: number = 0; i < posts.length; i++) {
      authors.push(posts[i].author);
    }
    return buildMentionCandidates(this.threadAuthor, authors);
  }

  /** 关闭回复浮层并主动收起键盘/焦点 */
  private closeReplyBox(): void {
    try {
      inputMethod.getController().stopInputSession();
    } catch (err) {
      Logger.warn(TAG, `[ThreadPage] stopInputSession failed: ${(err as Error).message}`);
    }
    try {
      this.getUIContext().getFocusController().clearFocus();
    } catch (err) {
      Logger.warn(TAG, `[ThreadPage] clearFocus failed: ${(err as Error).message}`);
    }
    this.showReplySheet = false;
  }

  /**
   * 打开内嵌底部回复浮层（替代原 bindSheet FIT_CONTENT，彻底杜绝键盘遮挡与拖拽冲突）
   * 普通回帖：要求 tid/fid/forumName；楼中楼回复：仅要求 tid + post.pid（不因 fid 缺失阻断回复）
   */
  openReplyBox(post?: PostInfo, initialMode: string = REPLY_MODE_KEYBOARD): void {
    const isFloorReply: boolean = post !== undefined && post.pid > 0;
    if (this.tid <= 0 || (!isFloorReply && (this.viewModel.forumId <= 0 || this.threadForumName.length === 0))) {
      this.showToast(getResourceString($r('app.string.reply_invalid_params')));
      return;
    }
    const target: ReplyTarget = new ReplyTarget();
    target.tid = this.tid;
    target.fid = this.viewModel.forumId;
    target.forumName = this.threadForumName;
    target.initialMode = initialMode;
    if (isFloorReply && post !== undefined) {
      target.postId = post.pid;
      target.replyUid = post.author.uid;
      target.replyUserName = post.author.name;
      target.replyUserPortrait = post.author.portrait;
      target.floor = post.floor;
      target.originalPost = post;
    }
    this.replyMentionCandidates = this.collectMentionCandidates();
    this.replyTarget = target;
    this.showReplySheet = true;
  }

  /**
   * 信息栏楼主图片 Builder（参考 PostItem.MediaImage 渲染逻辑）
   * 单图全宽 4:3，多图 1:1，点击跳转 ImageViewerPage
   */
  @Builder
  FirstPostMediaImage(index: number, isSingle: boolean) {
    Image(getMediaImageUrl(
      this.firstPostMediaList[index].thumbnail,
      this.firstPostMediaList[index].url,
      this.imageLoadTypeState.value,
      this.isWifiState.value
    ))
      .objectFit(ImageFit.Cover)
      .borderRadius(8)
      .backgroundColor($r('app.color.input_background'))
      .alt($r('app.media.startIcon'))
      .width('100%')
      .aspectRatio(isSingle ? 4 / 3 : 1)
      // A5 图片优化：帖子媒体图场景
      .syncLoad(false)
      .interpolation(ImageInterpolation.High)
      .autoResize(true)
      .onError(() => { /* 帖子媒体图加载失败静默处理 */ })
      // #92 HitTestMode.Transparent：让触控穿透到父 List，避免 fling 期间碰到图片导致触控丢失
      .hitTestBehavior(HitTestMode.Transparent)
      // #132 共享元素转场：源端 Image 绑定 shareId，与模态目标端 Image 配对
      // 必须配合 .transition() 使用，否则转场不触发且 Image 不显示
      .geometryTransition(`firstpost_${this.viewModel.getTid()}_${index}`, { follow: true })
      .transition(TransitionEffect.OPACITY.animation({ duration: 350, curve: Curve.Friction }))
      .onClick(() => {
        this.openFirstPostImageViewer(index);
      })
  }

  /**
   * #132 打开图片查看器（楼主楼层图片共享元素转场）
   * shareId 用 firstpost_+tid+index，与 PostItem 的 post_ 前缀区分避免冲突
   * 用 RouterUtil.pushWithTransition 跳转，animateTo + pushPathByName(false) 禁用系统转场
   */
  private openFirstPostImageViewer(index: number): void {
    const urls: string[] = this.firstPostMediaList.map((m: MediaInfo) => m.url);
    const shareId: string = `firstpost_${this.viewModel.getTid()}_${index}`;
    RouterUtil.pushWithTransition(
      RouterUtil.ROUTE_IMAGE_VIEWER_PAGE,
      new ImageViewerNavParams(urls, index, shareId),
      this.getUIContext()
    );
  }

  /** 回复框 builder：停靠在全屏底部浮层中，紧贴键盘上方，不遮挡、无手势冲突 */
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
      initialMode: this.replyTarget.initialMode,
      mentionCandidates: this.replyMentionCandidates,
      onSentSuccess: () => {
        this.closeReplyBox();
        // 普通回帖成功后定位到最新回复（楼中楼回复不影响楼层列表，不刷新）
        if (this.replyTarget.postId <= 0) {
          this.locateAfterReply();
        }
      },
      onClose: () => {
        this.closeReplyBox();
      }
    })
  }

  /** 底部输入栏按钮（图片/@/表情）提示开发中（#74 回帖页面后续实现） */
  showCommentToast(): void {
    this.showToast(getResourceString($r('app.string.page_developing')));
  }

  /**
   * #69 主题帖点赞/取消赞（objType=3, pid=0）
   * 乐观更新 + 失败回滚，对齐原 APP ThreadViewModel.kt
   * 注意：主题帖不是 PostInfo，不在 dataSource 中，直接操作 @Local 变量
   */
  async handleThreadAgree(): Promise<void> {
    if (this.isProcessingAgree) {
      return;
    }
    this.isProcessingAgree = true;
    // #121 触感反馈：主题首楼点赞属于强调交互，触发重震动
    VibratorUtil.heavy();
    const prevIsAgreed: boolean = this.threadIsAgreed;
    const prevAgreeNum: number = this.threadAgreeNum;
    // 真正乐观更新：先立即更新 UI 与弹跳动效，再异步请求接口，失败回滚
    if (prevIsAgreed) {
      this.threadIsAgreed = false;
      this.threadAgreeNum = Math.max(0, this.threadAgreeNum - 1);
    } else {
      this.threadIsAgreed = true;
      this.threadAgreeNum += 1;
      this.threadAgreeTrigger++;
    }
    try {
      if (prevIsAgreed) {
        await TiebaAPI.unagree(this.tid, 0, false, this.forumId);
      } else {
        await TiebaAPI.agree(this.tid, 0, false, this.forumId);
      }
      if (this.isDestroyed) {
        return;
      }
    } catch (err) {
      Logger.error(TAG, '[ThreadPage] handleThreadAgree failed: ' + (err as Error).message);
      if (this.isDestroyed) {
        return;
      }
      this.threadIsAgreed = prevIsAgreed;
      this.threadAgreeNum = prevAgreeNum;
      this.showToast((err as Error).message || getResourceString($r('app.string.follow_operation_failed')));
    } finally {
      this.isProcessingAgree = false;
    }
  }

  /**
   * #69 收藏/取消收藏
   * 调用 TiebaAPI.addStore/removeStore，Toast 反馈
   * 收藏状态本地管理（进入帖子时默认未收藏）
   */
  async handleThreadFavorite(): Promise<void> {
    if (this.isProcessingFavorite) {
      return;
    }
    this.isProcessingFavorite = true;
    // #121 触感反馈：收藏/取消收藏属于强调交互，触发重震动
    VibratorUtil.heavy();
    try {
      if (this.isFavorited) {
        await TiebaAPI.removeStore(this.tid);
      } else {
        await TiebaAPI.addStore(this.tid, 0);
      }
      // 页面可能在 await 期间销毁，检查标志位避免修改已销毁组件的 @State
      if (this.isDestroyed) {
        return;
      }
      if (this.isFavorited) {
        this.isFavorited = false;
        this.showToast(getResourceString($r('app.string.favorite_removed')));
      } else {
        this.isFavorited = true;
        this.showToast(getResourceString($r('app.string.favorite_added')));
      }
    } catch (err) {
      Logger.error(TAG, '[ThreadPage] handleThreadFavorite failed: ' + (err as Error).message);
      // 页面可能在 await 期间销毁，检查标志位避免修改已销毁组件的 @State
      if (this.isDestroyed) {
        return;
      }
      this.showToast((err as Error).message || getResourceString($r('app.string.follow_operation_failed')));
    } finally {
      this.isProcessingFavorite = false;
    }
  }

  /**
   * 分享按钮：调用系统分享面板（@kit.ShareKit systemShare）
   * 分享贴吧帖子链接 https://tieba.baidu.com/p/{tid}，UTD=HYPERLINK 直达浏览器
   * #194 分享按钮迁移到 titleBar menu 后无 anchor 节点，移除 anchor 参数，面板居中展示
   *
   * #109 A1 AppLinking：预留 generateAppLinkingUrl 入口
   * 当前 AGC 未开通 AppLinking 服务，generateAppLinkingUrl 会抛错自动降级使用 https URL
   * 后续在 AGC 控制台开通 AppLinking 并配置 domain 后，此处自动使用 AppLinking 短链
   */
  handleThreadShare(): void {
    if (this.tid <= 0) {
      this.showToast(getResourceString($r('app.string.share_developing')));
      return;
    }
    // #84 防抖锁：避免重复点击触发多个分享面板
    if (this.isSharing) {
      return;
    }
    this.isSharing = true;
    // #121 触感反馈：分享属于常规交互，触发轻震动
    VibratorUtil.light();

    // #API26 分享数据统一由 buildThreadShareData 构造（分享面板与碰一碰共用同一份数据）
    const shareData: systemShare.SharedData = this.buildThreadShareData();
    try {
      const controller: systemShare.ShareController = new systemShare.ShareController(shareData);
      // 获取 UIAbility 上下文（systemShare.show 要求 common.UIAbilityContext）
      // #84 判空：getHostContext 理论上返回 UIAbilityContext，但防御性判空避免强转 null 引发 NPE
      const uiContext: UIContext = this.getUIContext();
      const hostContext: common.UIAbilityContext | undefined = uiContext.getHostContext() as common.UIAbilityContext;
      if (hostContext === null || hostContext === undefined) {
        this.showToast(getResourceString($r('app.string.share_developing')));
        this.isSharing = false;
        return;
      }
      controller.on('dismiss', () => {
        Logger.info(TAG, '[ThreadPage] share panel closed');
        this.isSharing = false;
      });
      controller.show(hostContext, {
        previewMode: systemShare.SharePreviewMode.DEFAULT,
        selectionMode: systemShare.SelectionMode.SINGLE
      }).catch((err: Error) => {
        // show 失败时重置防抖锁，允许用户重试；成功时保持锁定，等 dismiss 回调重置
        Logger.error(TAG, `[ThreadPage] share show failed: ${err.message}`);
        this.showToast(err.message);
        this.isSharing = false;
      });
    } catch (err) {
      Logger.error(TAG, `[ThreadPage] share error: ${(err as Error).message}`);
      this.showToast((err as Error).message);
      this.isSharing = false;
    }
  }

  /**
   * 构造帖子分享数据（分享面板与碰一碰共用）
   * 标题/描述取自 viewModel；链接优先 AppLinking 短链，AGC 未开通时降级标准 https URL
   * @returns HYPERLINK 类型的分享数据
   */
  private buildThreadShareData(): systemShare.SharedData {
    const threadTitle: string = this.viewModel.threadTitle.length > 0
      ? this.viewModel.threadTitle
      : getResourceString($r('app.string.entry_app_name'));
    const description: string = this.viewModel.threadForumName.length > 0
      ? `${this.viewModel.threadForumName} - ${threadTitle}`
      : threadTitle;
    // #109 A1 AppLinking：优先尝试 AppLinking 短链，AGC 未开通时降级 https URL
    // generateAppLinkingUrl 同步抛错，try-catch 降级到 buildThreadShareUrl
    let shareUrl: string;
    try {
      shareUrl = generateAppLinkingUrl(this.tid, threadTitle);
      Logger.info(TAG, '[ThreadPage] share using AppLinking url');
    } catch (err) {
      // AGC 未开通预期路径：降级使用标准 https URL
      shareUrl = buildThreadShareUrl(this.tid, this.onlyAuthorMode);
      Logger.info(TAG, `[ThreadPage] share fallback to https url: ${(err as Error).message}`);
    }
    return buildHyperlinkShareData(shareUrl, threadTitle, description);
  }

  /**
   * 碰一碰分享数据构造器：tid 未就绪时返回 null（由 KnockShareUtil 引导用户）
   * @returns 分享数据；无有效 tid 时为 null
   */
  private buildKnockShareData(): systemShare.SharedData | null {
    if (this.tid <= 0) {
      return null;
    }
    return this.buildThreadShareData();
  }

  /**
   * 跳转用户主页（点击楼层头像/名字触发）
   * 参数对齐 ForumPage / FavoritePage 的 navigateToUserProfile
   */
  navigateToUserProfile(portrait: string, userName: string, uid: number): void {
    // #165 路由迁移：router.pushUrl → RouterUtil.push
    RouterUtil.push(RouterUtil.ROUTE_USER_PROFILE_PAGE,
      new UserProfileNavParams(portrait, userName, uid));
  }

  /**
   * #70 切换"只看楼主"模式
   * 切换后同步到 ViewModel 并重新加载第一页
   */
  toggleOnlyAuthor(): void {
    this.onlyAuthorMode = !this.onlyAuthorMode;
    this.viewModel.setOnlyAuthor(this.onlyAuthorMode);
    this.loadPosts(true).then(() => {
      // 列表已整体换页，回到顶部（对齐跳页行为）
      this.scrollToTopSoon();
    }).catch((err: Error) => {
      Logger.error(TAG, `[ThreadPage] toggleOnlyAuthor reload failed: ${err.message}`);
    });
  }

  /**
   * #70 切换回复排序（0=正序, 1=倒序, 2=热门）
   * 持久化到 AppStorage，同步到 ViewModel，重新加载第一页
   */
  changeSort(sort: number): void {
    if (sort === this.sortOrder) {
      return;
    }
    this.sortOrder = sort;
    AppStorage.setOrCreate<number>('thread_default_sort', sort);
    this.viewModel.setSort(sort);
    this.loadPosts(true).then(() => {
      // 列表已整体换页，回到顶部（对齐跳页行为）
      this.scrollToTopSoon();
    }).catch((err: Error) => {
      Logger.error(TAG, `[ThreadPage] changeSort reload failed: ${err.message}`);
    });
  }

  /**
   * #72 加载上一页
   * 调用 ViewModel.loadPrevious，成功后前置插入数据并滚动到第一条回复
   */
  loadPreviousPage(): void {
    this.viewModel.loadPrevious().then((success: boolean) => {
      // 页面可能在 await 期间销毁，检查标志位避免操作已销毁组件的 dataSource 和 @State
      if (this.isDestroyed) {
        return;
      }
      if (success) {
        if (this.filterAuthorUid > 0) {
          this.applyDisplayedPosts(true);
        } else {
          // 前置插入新数据到 dataSource 头部
          this.dataSource.prependData(this.viewModel.lastPrevList);
          this.postCount = this.dataSource.totalCount();
        }
        this.hasPrev = this.viewModel.hasPrev;
        this.isLoadingPrevious = this.viewModel.isLoadingPrevious;
        // 滚动到第一条新加载的回复（跳过 LoadPreviousBtn 本身，index=1）
        // 保存句柄，aboutToDisappear 时清理避免页面销毁后回调报错
        this.scrollTimer = setTimeout(() => {
          if (!this.isDestroyed) {
            this.scroller.scrollToIndex(SCROLL_TO_NEW_REPLY_INDEX, false);
          }
          this.scrollTimer = -1;
        }, SCROLL_TO_FIRST_REPLY_DELAY_MS);
      } else {
        this.errorMessage = this.viewModel.loadingState.error;
        this.isLoadingPrevious = this.viewModel.isLoadingPrevious;
      }
    }).catch((err: Error) => {
      Logger.error(TAG, `[ThreadPage] loadPreviousPage failed: ${err.message}`);
    });
  }

  /**
   * #72 跳转到指定页码
   * @param page 目标页码（1-based）
   */
  jumpToPage(page: number): void {
    if (page < 1) {
      this.showToast(getResourceString($r('app.string.jump_page_invalid')));
      return;
    }
    if (this.totalPage > 0 && page > this.totalPage) {
      this.showToast(getResourceString($r('app.string.jump_page_exceed', this.totalPage)));
      return;
    }
    this.viewModel.jumpToPage(page).then((success: boolean) => {
      // 页面可能在 await 期间销毁，检查标志位避免操作已销毁组件的 dataSource 和 @State
      if (this.isDestroyed) {
        return;
      }
      if (success) {
        this.syncState();
        // 滚动到列表顶部
        this.scroller.scrollToIndex(0, false);
      } else {
        this.errorMessage = this.viewModel.loadingState.error;
      }
    }).catch((err: Error) => {
      Logger.error(TAG, `[ThreadPage] jumpToPage failed: ${err.message}`);
    });
  }

  /**
   * 列表布局就绪后滚动到顶部（延迟等待数据源变化后的布局，定时器模式对齐 loadPreviousPage）
   * 用于排序/只看楼主/沉浸模式切换后整体换页的场景（对齐跳页后回顶行为）
   */
  private scrollToTopSoon(): void {
    if (this.scrollTimer >= 0) {
      clearTimeout(this.scrollTimer);
    }
    this.scrollTimer = setTimeout(() => {
      this.scrollTimer = -1;
      if (!this.isDestroyed) {
        this.scroller.scrollToIndex(0, false);
      }
    }, REPLY_LOCATE_SCROLL_DELAY_MS);
  }

  /** 列表布局就绪后滚动到底部（正序回帖成功后让最新回复可见） */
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

  /**
   * 普通回帖成功后定位到最新回复：
   * - 正序：新回复在末页末尾，跳转最后一页并滚动到底部
   *   （原先整页刷新回第 1 页，多页长帖刷新后看不到自己的回复，且丢失已加载页与滚动位置）
   * - 倒序/热门：新回复在首页附近，刷新第一页并回到顶部
   */
  private locateAfterReply(): void {
    if (this.sortOrder !== SORT_ASC) {
      this.loadPosts(true).then(() => {
        this.scrollToTopSoon();
      }).catch((err: Error) => {
        Logger.error(TAG, `[ThreadPage] reload after reply failed: ${err.message}`);
      });
      return;
    }
    this.viewModel.jumpToPage(this.totalPage).then((success: boolean) => {
      if (this.isDestroyed) {
        return;
      }
      if (!success) {
        this.errorMessage = this.viewModel.loadingState.error;
        return;
      }
      this.syncState();
      // 回帖可能使总页数 +1（跳转时 totalPage 还是旧值），仍有更多时对最新末页补跳一次
      if (this.hasMore && this.totalPage > this.currentPageMax) {
        this.locateAfterReply();
        return;
      }
      this.scrollToBottomSoon();
    }).catch((err: Error) => {
      Logger.error(TAG, `[ThreadPage] locateAfterReply failed: ${err.message}`);
    });
  }

  /**
   * #72 切换沉浸模式（纯净阅读，对齐 Android ThreadPage onImmersiveModeClick）
   * 进入沉浸模式时如果当前不是"只看楼主"，强制切换到只看楼主
   */
  toggleImmersiveMode(): void {
    if (!this.isImmersiveMode && !this.onlyAuthorMode) {
      // 进入沉浸模式前强制切换到只看楼主（对齐 Android 原版）
      this.onlyAuthorMode = true;
      this.viewModel.setOnlyAuthor(true);
      this.loadPosts(true).then(() => {
        // 列表已整体换页，回到顶部
        this.scrollToTopSoon();
      }).catch((err: Error) => {
        Logger.error(TAG, `[ThreadPage] immersiveMode reload failed: ${err.message}`);
      });
    }
    this.isImmersiveMode = !this.isImmersiveMode;
  }

  /**
   * #72 显示跳转楼层对话框
   * 对齐 Android PromptDialog，输入页码后跳转
   */
  showJumpPageDialog(): void {
    // 每次打开时重新构造 controller，传入最新 currentPage/totalPage，避免 aboutToAppear 时快照过期
    this.jumpPageDialogController = new CustomDialogController({
      builder: JumpPageDialog({
        currentPage: this.currentPageMax,
        totalPage: this.totalPage,
        onConfirm: (page: number) => {
          this.jumpToPage(page);
        }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center
    });
    this.jumpPageDialogController.open();
  }

  /**
   * 排序二级菜单（showActionMenu 限制 6 项，排序 3 项拆为二级菜单）
   * 正序 / 倒序 / 热门，当前排序前加 ✓ 标记
   */
  private showSortMenu(): void {
    this.getUIContext().getPromptAction().showActionMenu({
      title: getResourceString($r('app.string.menu_sort')),
      buttons: [
        { text: (this.sortOrder === 0 ? '✓ ' : '') + getResourceString($r('app.string.menu_sort_asc')),
          color: $r('app.color.text_primary') },
        { text: (this.sortOrder === 1 ? '✓ ' : '') + getResourceString($r('app.string.menu_sort_desc')),
          color: $r('app.color.text_primary') },
        { text: (this.sortOrder === 2 ? '✓ ' : '') + getResourceString($r('app.string.menu_sort_hot')),
          color: $r('app.color.text_primary') }
      ]
    }).then((result) => {
      switch (result.index) {
        case 0: this.changeSort(0); break;
        case 1: this.changeSort(1); break;
        case 2: this.changeSort(2); break;
        default: break;
      }
    }).catch((err: Error) => {
      Logger.error(TAG, `[ThreadPage] showSortMenu failed: ${err.message}`);
    });
  }

  /**
   * 顶部信息栏 Builder：吧头像 + 吧名（主行）+ 楼主名（副行），固定在 titleBar 不随滚动消失
   * 点击吧头像/吧名直达该吧主页；点击楼主名直达楼主个人主页
   */
  @Builder
  forumAvatarBuilder() {
    Row() {
      // 吧头像（36x36 圆形，点击直达贴吧）
      Row() {
        if (this.forumAvatar.length > 0 && shouldLoad(this.imageLoadTypeState.value, this.isWifiState.value)) {
          Image(getAvatarImageUrl(this.forumAvatar, this.imageLoadTypeState.value, this.isWifiState.value))
            .width(36)
            .height(36)
            .borderRadius(18)
            .objectFit(ImageFit.Cover)
            .backgroundColor($r('app.color.input_background'))
            .alt($r('app.media.startIcon'))
            .syncLoad(true)
            .interpolation(ImageInterpolation.Low)
            .onError(() => { /* 头像加载失败静默处理 */ })
        } else {
          Column() {
            Text(this.threadForumName.length > 0 ? this.threadForumName.charAt(0).toUpperCase() : '?')
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .fontColor(Color.White)
          }
          .width(36)
          .height(36)
          .borderRadius(18)
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
          .linearGradient({
            angle: 135,
            colors: [[this.themeState.primary, 0.0], [$r('app.color.accent_blue'), 1.0]]
          })
        }
      }
      .flexShrink(0)
      .hitTestBehavior(HitTestMode.Block)
      .onClick(() => {
        if (this.threadForumName.length > 0) {
          RouterUtil.pushForum(this.threadForumName, this.forumAvatar);
        }
      })

      // 吧名（上行）+ 楼主名（下行）：深楼滚动时依然一目了然所属吧与楼主
      Column({ space: 1 }) {
        if (this.threadForumName.length > 0) {
          Text(formatForumDisplayName(this.threadForumName))
            .fontSize(15)
            .fontWeight(600)
            .fontColor($r('app.color.text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .hitTestBehavior(HitTestMode.Block)
            .onClick(() => {
              RouterUtil.pushForum(this.threadForumName, this.forumAvatar);
            })
        }

        if (resolveAuthorDisplayName(this.threadAuthor, '').length > 0) {
          Text(getResourceString(
            $r('app.string.thread_topbar_op_format', resolveAuthorDisplayName(this.threadAuthor, ''))
          ))
            .fontSize(11.5)
            .fontColor($r('app.color.text_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .hitTestBehavior(HitTestMode.Block)
            .onClick(() => {
              if (this.threadAuthor.uid > 0 || this.threadAuthor.portrait.length > 0) {
                this.navigateToUserProfile(
                  this.threadAuthor.portrait,
                  this.threadAuthor.name,
                  this.threadAuthor.uid
                );
              }
            })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .justifyContent(FlexAlign.Center)
      .margin({ left: 8 })
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    // left 60 避让返回按钮，right 48 避让更多按钮
    .padding({ left: 60, right: 48 })
    .alignItems(VerticalAlign.Center)
  }

  /**
   * 悬浮底栏 Builder（单胶囊沉浸光感，HdsTabs tabBar）
   * 内部布局：[回复区 | 细分隔线 | 工具区（评论数/点赞/收藏/分享）]
   * 关键约束（API 23）：双胶囊+沉浸光感不可兼得（需 API 24 的 barLayoutMode:HORIZONTAL）
   * 用户接受单胶囊方案：所有按钮共享一个胶囊，外层 HDS 沉浸材质统一渲染
   * Builder 内部禁止加 backgroundBlurStyle/backgroundColor/borderRadius（避免与外层材质叠加形成白色内层）
   */
  @Builder
  FloatingTabBar() {
    Row({ space: 0 }) {
      // 回复区（左）：写评论入口（自适应字号避免窄屏/大字号截断成"写..."）
      Row({ space: 6 }) {
        Image($r('app.media.ic_message'))
          .width(18)
          .height(18)
          .fillColor($r('app.color.text_primary'))
          .syncLoad(true)
          .interpolation(ImageInterpolation.Low)
          .flexShrink(0)
        Text($r('app.string.reply_hint'))
          .fontSize(14)
          .minFontSize(11)
          .maxFontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1.5)
      .height('100%')
      .padding({ left: 8, right: 4 })
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)
      .hitTestBehavior(HitTestMode.Block)
      .onClick(() => {
        this.openReplyBox();
      })

      // 细分隔线：视觉分隔回复区与工具区，精简左右留白释放按钮文字空间
      Divider()
        .vertical(true)
        .strokeWidth(1)
        .height(20)
        .color($r('app.color.divider'))
        .opacity(0.6)
        .margin({ left: 8, right: 8 })

      // 工具区（右）：评论数 + 点赞 + 收藏 + 分享
      Row({ space: 0 }) {
        // 评论数（点击在主帖与评论区之间智能定位）
        Column() {
          Image($r('app.media.ic_message'))
            .width(16)
            .height(16)
            .fillColor($r('app.color.text_secondary'))
            .syncLoad(true)
            .interpolation(ImageInterpolation.Low)
          Text(formatCount(this.threadReplyNum))
            .fontSize(11)
            .minFontSize(9)
            .maxFontSize(11)
            .fontColor($r('app.color.text_secondary'))
            .fontWeight(FontWeight.Medium)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: 2 })
        }
        .layoutWeight(1)
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .hitTestBehavior(HitTestMode.Block)
        .onClick(() => {
          this.jumpToCommentsOrTop();
        })

        // 点赞（主题帖 objType=3，乐观更新 + 失败回滚）
        Column() {
          Image($r('app.media.ic_like'))
            .width(16)
            .height(16)
            .fillColor(this.threadIsAgreed ? this.themeState.accentText : $r('app.color.text_secondary'))
            .syncLoad(true)
            .interpolation(ImageInterpolation.Low)
          Text(formatCount(this.threadAgreeNum))
            .fontSize(11)
            .minFontSize(9)
            .maxFontSize(11)
            .fontColor(this.threadIsAgreed ? this.themeState.accentText : $r('app.color.text_secondary'))
            .fontWeight(FontWeight.Medium)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: 2 })
        }
        .layoutWeight(1)
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .hitTestBehavior(HitTestMode.Block)
        .onClick(() => {
          this.handleThreadAgree().catch((err: Error) => {
            Logger.error(TAG, `[ThreadPage] handleThreadAgree failed: ${err.message}`);
          });
        })

        // 收藏（纵向布局：图标在上，文字自适应字号不截断）
        Column() {
          Image($r('app.media.ic_star'))
            .width(16)
            .height(16)
            .fillColor(this.isFavorited ? this.themeState.accentText : $r('app.color.text_secondary'))
            .syncLoad(true)
            .interpolation(ImageInterpolation.Low)
          Text($r('app.string.menu_favorite'))
            .fontSize(11)
            .minFontSize(9)
            .maxFontSize(11)
            .maxLines(1)
            .fontColor(this.isFavorited ? this.themeState.accentText : $r('app.color.text_secondary'))
            .margin({ top: 2 })
        }
        .layoutWeight(1)
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .hitTestBehavior(HitTestMode.Block)
        .onClick(() => {
          this.handleThreadFavorite().catch((err: Error) => {
            Logger.error(TAG, `[ThreadPage] handleThreadFavorite failed: ${err.message}`);
          });
        })

        // 分享（纵向布局：图标在上，文字自适应字号不截断）
        Column() {
          Image($r('app.media.ic_share'))
            .width(16)
            .height(16)
            .fillColor($r('app.color.text_secondary'))
            .syncLoad(true)
            .interpolation(ImageInterpolation.Low)
          Text($r('app.string.menu_share'))
            .fontSize(11)
            .minFontSize(9)
            .maxFontSize(11)
            .maxLines(1)
            .fontColor($r('app.color.text_secondary'))
            .margin({ top: 2 })
        }
        .layoutWeight(1)
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .hitTestBehavior(HitTestMode.Block)
        .onClick(() => {
          this.handleThreadShare();
        })
      }
      .layoutWeight(3)
      .height('100%')
      .padding({ right: 6 })
      .justifyContent(FlexAlign.SpaceEvenly)
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .height('100%')
  }

  aboutToDisappear(): void {
    // 标记组件已销毁，所有进行中的 async 任务完成后检查此标志，避免修改已销毁组件的 @State
    this.isDestroyed = true;
    // #84 清理 setTimeout 句柄，避免页面销毁后回调触发 scroller.scrollToIndex / requestFocus 报错
    if (this.scrollTimer >= 0) {
      clearTimeout(this.scrollTimer);
      this.scrollTimer = -1;
    }
    // #API26 注销碰一碰分享监听，避免页面销毁后仍可触发跨端分享
    unregisterKnockShare();
    // #203 清理 ViewModel 持有的 DataSource 与数据落地监听，防止内存泄漏
    this.viewModel.setDataReadyListener(null);
    this.viewModel.setDataSource(null);
    // #84 关闭跳页对话框，避免页面销毁后 CustomDialog 持有已销毁组件引用导致内存泄漏
    if (this.jumpPageDialogController !== null) {
      this.jumpPageDialogController.close();
      this.jumpPageDialogController = null;
    }
    // #84 关闭回复 sheet，避免 sheet 内 ReplyBox 闭包引用已销毁组件
    this.showReplySheet = false;
    // 重置状态锁，避免异步任务在组件销毁后仍持有锁导致后续逻辑异常
    this.isProcessingAgree = false;
    this.isProcessingFavorite = false;
    this.isSharing = false;
    this.isLoading = false;
    this.isRefreshing = false;
    this.isLoadingPrevious = false;
  }

  /**
   * 评论区快捷筛选与排序工具条（借鉴 Reddit / B站 / 小红书 / 贴吧：1 次点击即切排序与只看楼主）
   */
  @Builder
  CommentHeaderBar() {
    if (this.threadTitle.length > 0 && !this.isImmersiveMode) {
      ListItem() {
        Column({ space: 8 }) {
          // 响应式自动换行：宽屏单行排布，窄屏/大字号/大评论数时右侧筛选组整组优雅换行，杜绝小字截断与竖拆
          Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween, alignItems: ItemAlign.Center }) {
            Row({ space: 6 }) {
              Row()
                .width(3)
                .height(14)
                .borderRadius(2)
                .backgroundColor(this.themeState.accentText)
              Text(this.threadReplyNum > 0
                ? getResourceString($r('app.string.comment_section_count', formatCount(this.threadReplyNum)))
                : getResourceString($r('app.string.comment_section_title')))
                .fontSize(14)
                .fontWeight(600)
                .fontColor($r('app.color.text_primary'))
                .maxLines(1)
            }
            .alignItems(VerticalAlign.Center)
            .margin({ top: 3, bottom: 3, right: 8 })

            Row({ space: 6 }) {
              // 一键「只看楼主」胶囊
              Text($r('app.string.menu_see_lz'))
                .fontSize(12)
                .minFontSize(10)
                .maxFontSize(12)
                .maxLines(1)
                .flexShrink(0)
                .fontWeight(this.onlyAuthorMode ? FontWeight.Medium : FontWeight.Normal)
                .fontColor(this.onlyAuthorMode ? this.themeState.accentText : $r('app.color.text_secondary'))
                .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                .backgroundColor(this.onlyAuthorMode ? this.themeState.badgeBg : $r('app.color.card_background'))
                .border({
                  width: BORDER_HAIRLINE,
                  color: this.onlyAuthorMode ? this.themeState.accentText : $r('app.color.divider')
                })
                .borderRadius(RADIUS_PILL)
                .hitTestBehavior(HitTestMode.Block)
                .onClick(() => {
                  VibratorUtil.light();
                  this.toggleOnlyAuthor();
                })

              // 正序 / 倒序 / 热门 分段排序胶囊
              Row({ space: 2 }) {
                this.SortSegmentChip($r('app.string.menu_sort_asc'), SORT_ASC)
                this.SortSegmentChip($r('app.string.menu_sort_desc'), SORT_DESC)
                this.SortSegmentChip($r('app.string.menu_sort_hot'), SORT_HOT)
              }
              .padding(2)
              .backgroundColor($r('app.color.comment_surface'))
              .border({ width: BORDER_HAIRLINE, color: $r('app.color.comment_surface_border') })
              .borderRadius(RADIUS_PILL)
            }
            .alignItems(VerticalAlign.Center)
            .margin({ top: 3, bottom: 3 })
          }
          .width('100%')

          // "只看 TA" 激活提示条
          if (this.filterAuthorUid > 0) {
            Row() {
              Text(getResourceString($r('app.string.comment_filtering_author', this.filterAuthorName)))
                .fontSize(12)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.themeState.accentText)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)

              Text($r('app.string.comment_clear_filter'))
                .fontSize(12)
                .maxLines(1)
                .flexShrink(0)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text_secondary'))
                .padding({ left: 10, right: 2, top: 2, bottom: 2 })
                .hitTestBehavior(HitTestMode.Block)
                .onClick(() => {
                  VibratorUtil.light();
                  this.clearAuthorFilter();
                })
            }
            .width('100%')
            .padding({ left: 12, right: 12, top: 8, bottom: 8 })
            .backgroundColor(this.themeState.badgeBg)
            .borderRadius(RADIUS_SM)
            .alignItems(VerticalAlign.Center)
          }
        }
        .width('100%')
        .padding({ left: 2, right: 2, top: 2, bottom: 2 })
      }
      .margin({ top: 2, bottom: 10 })
    }
  }

  @Builder
  SortSegmentChip(label: Resource, sortValue: number) {
    Text(label)
      .fontSize(11.5)
      .minFontSize(10)
      .maxFontSize(11.5)
      .maxLines(1)
      .flexShrink(0)
      .fontWeight(this.sortOrder === sortValue ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(this.sortOrder === sortValue ? this.themeState.accentText : $r('app.color.text_secondary'))
      .padding({ left: 8, right: 8, top: 4, bottom: 4 })
      .backgroundColor(this.sortOrder === sortValue ? $r('app.color.card_background') : Color.Transparent)
      .borderRadius(RADIUS_PILL)
      .hitTestBehavior(HitTestMode.Block)
      .onClick(() => {
        VibratorUtil.light();
        this.changeSort(sortValue);
      })
  }

  /**
   * 评论区空状态卡片（0 条评论 / 只看楼主无回复 / 只看 TA 无回复）
   */
  @Builder
  CommentEmptyCard() {
    ListItem() {
      Column({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.ellipsis_message'))
          .fontSize(32)
          .fontColor([$r('app.color.text_caption')])

        Text(this.filterAuthorUid > 0
          ? $r('app.string.comment_empty_filter_author')
          : (this.onlyAuthorMode
            ? $r('app.string.comment_empty_only_author')
            : $r('app.string.comment_empty_title')))
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_secondary'))

        if (this.filterAuthorUid > 0) {
          Text($r('app.string.comment_clear_filter'))
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.themeState.accentText)
            .padding({ left: 16, right: 16, top: 7, bottom: 7 })
            .backgroundColor(this.themeState.badgeBg)
            .borderRadius(RADIUS_PILL)
            .margin({ top: 4 })
            .hitTestBehavior(HitTestMode.Block)
            .onClick(() => {
              this.clearAuthorFilter();
            })
        } else if (!this.onlyAuthorMode) {
          Text($r('app.string.comment_empty_desc'))
            .fontSize(12)
            .fontColor($r('app.color.text_caption'))

          Text($r('app.string.comment_write_first'))
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.themeState.accentText)
            .padding({ left: 18, right: 18, top: 7, bottom: 7 })
            .backgroundColor(this.themeState.badgeBg)
            .borderRadius(RADIUS_PILL)
            .margin({ top: 4 })
            .hitTestBehavior(HitTestMode.Block)
            .onClick(() => {
              this.openReplyBox();
            })
        }
      }
      .width('100%')
      .padding({ top: 32, bottom: 32, left: 20, right: 20 })
      .backgroundColor($r('app.color.card_background'))
      .borderRadius(RADIUS_CARD)
      .border({ width: BORDER_HAIRLINE, color: $r('app.color.divider') })
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)
    }
    .margin({ top: 0, bottom: 16 })
  }

  /**
   * 帖子列表（信息栏 + 评论筛选条 + 上一页按钮 + 楼层 LazyForEach + 尾部加载中 + 悬浮回顶/退出沉浸）
   */
  @Builder
  PostList() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      List({ scroller: this.scroller }) {
        // 帖子信息栏（OP作者 + 标题 + 楼主正文 + 楼主图片/视频 + 统计/点赞）
        this.FirstPostHeader()

        // 评论区概览与快捷筛选条（只看楼主 + 正序/倒序/热门 + 只看TA提示）
        this.CommentHeaderBar()

        this.LoadPrevButton()

        // 评论区空状态
        if (!this.isLoading && this.errorMessage.length === 0 && this.postCount === 0 && this.threadTitle.length > 0) {
          this.CommentEmptyCard()
        }

        // 楼层列表
        LazyForEach(this.dataSource, (post: PostInfo, index: number) => {
          ListItem() {
            PostItem({
              post: post,
              isAuthor: post.author.uid === this.threadAuthorUid && this.threadAuthorUid > 0,
              threadAuthorUid: this.threadAuthorUid,
              isFilteredAuthor: this.filterAuthorUid > 0 && post.author.uid === this.filterAuthorUid,
              immersiveMode: this.isImmersiveMode,
              imageLoadType: this.imageLoadTypeState.value,
              isWifi: this.isWifiState.value,
              themeState: this.themeState,
              commentPreviewEnabled: this.commentPreviewState.value,
              onAgreeClick: (p: PostInfo) => {
                this.handleAgree(p).catch((err: Error) => {
                  Logger.error(TAG, `[ThreadPage] handleAgree failed: ${err.message}`);
                });
              },
              onDisagreeClick: (p: PostInfo) => {
                this.handleDisagree(p).catch((err: Error) => {
                  Logger.error(TAG, `[ThreadPage] handleDisagree failed: ${err.message}`);
                });
              },
              onCommentClick: () => this.navigateToSubPosts(post),
              onReplyClick: (p: PostInfo) => this.openReplyBox(p),
              onAuthorClick: () => this.navigateToUserProfile(
                post.author.portrait,
                post.author.name,
                post.author.uid
              ),
              onAtClick: (uid: number, name: string) => this.navigateToUserProfile('', name, uid),
              onLinkClick: (link: string) => this.handleLinkClick(link),
              onFilterAuthorClick: (uid: number, name: string) => this.toggleFilterAuthor(uid, name),
              onCopyLinkClick: (p: PostInfo) => this.handleCopyPostLink(p)
            })
          }
          .margin({ top: 0, bottom: 10 })
        }, (post: PostInfo) => `${post.pid}`)

        if (this.isLoading && this.postCount > 0) {
          ListItem() {
            LoadingView({ message: getResourceString($r('app.string.loading_more')) })
              .height(60)
              .margin({ left: 0, right: 0 })
          }
        }
      }
      .width('100%')
      .height('100%')
      .divider({ strokeWidth: 0 })
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
      .cachedCount(8, true)
      // #194 clip(false) + cachedCount(_, true) 让内容穿透到 titleBar 下方做模糊
      .clip(false)
      // #194 混合式：padding top 移到外层 Column，List 仅留小间距
      .padding({ left: 16, right: 16, top: 8 })
      .backgroundColor($r('app.color.page_background'))
      .onScrollIndex((firstIndex: number) => {
        const shouldShow: boolean = firstIndex >= 3;
        if (shouldShow !== this.showBackToTop) {
          this.showBackToTop = shouldShow;
        }
      })
      .onReachEnd(() => this.onReachEnd())

      // 深楼浏览一键「回顶」轻胶囊浮标
      if (this.showBackToTop && !this.isImmersiveMode) {
        Row({ space: 4 }) {
          Text('↑')
            .fontSize(13)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.themeState.accentText)
          Text($r('app.string.comment_back_to_top'))
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
        }
        .padding({ left: 12, right: 12, top: 8, bottom: 8 })
        .backgroundColor($r('app.color.card_background'))
        .border({ width: BORDER_HAIRLINE, color: $r('app.color.divider') })
        .borderRadius(RADIUS_PILL)
        .margin({ right: 16, bottom: 14 })
        .transition(TransitionEffect.OPACITY.animation({ duration: 200, curve: Curve.EaseOut }))
        .hitTestBehavior(HitTestMode.Block)
        .onClick(() => {
          VibratorUtil.light();
          this.scroller.scrollToIndex(0, true);
        })
      }

      // 沉浸模式出口浮标（解决隐藏顶栏与底栏后无法退出的 UX 痛点）
      if (this.isImmersiveMode) {
        Row({ space: 4 }) {
          Image($r('app.media.ic_eye'))
            .width(14)
            .height(14)
            .fillColor($r('app.color.text_primary'))
            .syncLoad(true)
            .interpolation(ImageInterpolation.Low)
          Text($r('app.string.comment_exit_immersive'))
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
        }
        .padding({ left: 12, right: 12, top: 8, bottom: 8 })
        .backgroundColor($r('app.color.card_background'))
        .border({ width: BORDER_HAIRLINE, color: $r('app.color.divider') })
        .borderRadius(RADIUS_PILL)
        .opacity(0.9)
        .margin({ right: 16, bottom: 24 })
        .transition(TransitionEffect.OPACITY.animation({ duration: 200, curve: Curve.EaseOut }))
        .hitTestBehavior(HitTestMode.Block)
        .onClick(() => {
          VibratorUtil.light();
          this.toggleImmersiveMode();
        })
      }
    }
    .width('100%')
    .layoutWeight(1)
    .clip(false)
  }

  /**
   * 帖子信息栏（楼主作者行 + 标题 + 楼主正文 + 媒体/视频 + meta 行 + 点赞）
   */
  @Builder
  FirstPostHeader() {
    if (this.threadTitle.length > 0) {
      ListItem() {
        Column() {
          // 楼主原帖顶部强调色细条（快速与下方纯白/深灰评论卡片形成视觉区隔）
          Row()
            .width('100%')
            .height(3)
            .backgroundColor(this.themeState.accentText)
            .opacity(0.85)

          Column() {
            // 楼主作者信息行（非沉浸模式下展示，点击直达楼主主页）
            if (!this.isImmersiveMode && (this.threadAuthor.uid > 0 || this.threadAuthor.name.length > 0 || this.threadAuthor.nickname.length > 0)) {
              Row() {
                Image(getAvatarImageUrl(this.threadAuthor.avatar, this.imageLoadTypeState.value, this.isWifiState.value))
                  .width(34)
                  .height(34)
                  .borderRadius(17)
                  .objectFit(ImageFit.Cover)
                  .backgroundColor($r('app.color.input_background'))
                  .alt($r('app.media.startIcon'))
                  .border({ width: 1.5, color: this.themeState.accentText })
                  .syncLoad(false)
                  .interpolation(ImageInterpolation.Low)
                  .onError(() => { /* 头像加载失败静默处理 */ })
                  .hitTestBehavior(HitTestMode.Transparent)

                Column() {
                  Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center }) {
                    Text(resolveAuthorDisplayName(this.threadAuthor))
                      .fontSize(14)
                      .fontWeight(600)
                      .fontColor($r('app.color.text_primary'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .margin({ right: 6, top: 1, bottom: 1 })

                    AuthorBadgesRow({
                      isAuthor: true,
                      isBawu: this.threadAuthor.isBawu,
                      level: this.threadAuthor.level,
                      themeState: this.themeState
                    })
                  }

                  if (this.threadCreateTime > 0) {
                    Text(formatRelativeTime(this.threadCreateTime))
                      .fontSize(12)
                      .fontColor($r('app.color.text_caption'))
                      .margin({ top: 1 })
                  }
                }
                .alignItems(HorizontalAlign.Start)
                .margin({ left: 10 })
                .layoutWeight(1)
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)
              .margin({ bottom: 10 })
              .hitTestBehavior(HitTestMode.Transparent)
              .onClick(() => {
                if (this.threadAuthor.uid > 0 || this.threadAuthor.portrait.length > 0) {
                  this.navigateToUserProfile(
                    this.threadAuthor.portrait,
                    this.threadAuthor.name,
                    this.threadAuthor.uid
                  );
                }
              })
            }

            Text(this.threadTitle)
              .fontSize(18)
              .fontWeight(600)
              .fontColor($r('app.color.text_primary'))
              .lineHeight(26)

            // 楼主正文 fragments（复用 RichContentText，修复表情 https Bug 并接入 SafeLinkUtil）
            if (this.firstPostFragments.length > 0) {
              Column() {
                RichContentText({
                  fragments: this.firstPostFragments,
                  themeState: this.themeState,
                  fontSize: 15,
                  lineHeight: 24,
                  textColor: $r('app.color.text_primary'),
                  emojiSize: 20,
                  onAtClick: (uid: number, name: string) => {
                    this.navigateToUserProfile('', name, uid);
                  },
                  onLinkClick: (link: string) => {
                    this.handleLinkClick(link);
                  }
                })
              }
              .width('100%')
              .margin({ top: 10 })
            }

            // 楼主图片 mediaList（缩略图，点击跳转 ImageViewerPage）
            if (this.firstPostMediaList.length > 0) {
              Flex({ direction: FlexDirection.Row, wrap: FlexWrap.Wrap }) {
                ForEach(this.firstPostMediaList, (media: MediaInfo, index: number) => {
                  Row() {
                    this.FirstPostMediaImage(index, this.firstPostMediaList.length === 1)
                  }
                  .width(this.firstPostMediaList.length === 1 ? '100%' : '48%')
                  .margin({ right: index % 2 === 0 && this.firstPostMediaList.length > 1 ? '4%' : 0, bottom: 4 })
                }, (media: MediaInfo, idx: number) => `${media.url}_${idx}`)
              }
              .width('100%')
              .margin({ top: 10 })
            }

            // #151 楼主帖视频碎片渲染（走预提取列表，无视频时 0 开销跳过）
            if (this.firstPostVideoFragments.length > 0) {
              ForEach(this.firstPostVideoFragments, (frag: ContentFragment, idx: number) => {
                VideoCoverPlaceholder({
                  videoUrl: frag.videoUrl,
                  coverUrl: frag.coverUrl,
                  videoWidth: frag.videoWidth,
                  videoHeight: frag.videoHeight,
                  imageLoadType: this.imageLoadTypeState.value,
                  isWifi: this.isWifiState.value,
                  themeState: this.themeState
                })
                  .margin({ top: 10 })
              }, (frag: ContentFragment, idx: number) => `firstpost_video_${idx}_${frag.videoUrl}`)
            }

            Row() {
              if (this.threadViewNum > 0) {
                Row() {
                  Image($r('app.media.ic_eye'))
                    .width(14)
                    .height(14)
                    .fillColor($r('app.color.text_caption'))
                    .syncLoad(true)
                    .interpolation(ImageInterpolation.Low)
                    .hitTestBehavior(HitTestMode.Transparent)
                  Text(formatCount(this.threadViewNum))
                    .fontSize(12)
                    .maxLines(1)
                    .fontColor($r('app.color.text_caption'))
                    .margin({ left: 3 })
                }
                .alignItems(VerticalAlign.Center)
              }
              Row() {
                Image($r('app.media.ic_message'))
                  .width(14)
                  .height(14)
                  .fillColor($r('app.color.text_caption'))
                  .syncLoad(true)
                  .interpolation(ImageInterpolation.Low)
                  .hitTestBehavior(HitTestMode.Transparent)
                Text(formatCount(this.threadReplyNum))
                  .fontSize(12)
                  .maxLines(1)
                  .fontColor($r('app.color.text_caption'))
                  .margin({ left: 3 })
              }
              .alignItems(VerticalAlign.Center)
              .margin({ left: this.threadViewNum > 0 ? 12 : 0 })

              if (this.isImmersiveMode && this.threadCreateTime > 0) {
                Text(formatRelativeTime(this.threadCreateTime))
                  .fontSize(12)
                  .maxLines(1)
                  .fontColor($r('app.color.text_caption'))
                  .margin({ left: 12 })
              }

              Blank()

              // #69 主题帖点赞按钮（SymbolGlyph + BounceSymbolEffect + 真乐观更新）
              Row({ space: 4 }) {
                SymbolGlyph(this.threadIsAgreed ? $r('sys.symbol.hand_thumbsup_fill') : $r('sys.symbol.hand_thumbsup'))
                  .fontSize(16)
                  .fontColor([this.threadIsAgreed ? this.themeState.accentText : $r('app.color.text_caption')])
                  .symbolEffect(new BounceSymbolEffect(EffectScope.WHOLE, EffectDirection.UP), this.threadAgreeTrigger)
                  .hitTestBehavior(HitTestMode.Transparent)
                if (this.threadAgreeNum > 0) {
                  Text(formatCount(this.threadAgreeNum))
                    .fontSize(12)
                    .maxLines(1)
                    .fontWeight(this.threadIsAgreed ? FontWeight.Medium : FontWeight.Normal)
                    .fontColor(this.threadIsAgreed ? this.themeState.accentText : $r('app.color.text_caption'))
                }
              }
              .alignItems(VerticalAlign.Center)
              .padding({ left: 8, right: 2, top: 4, bottom: 4 })
              .hitTestBehavior(HitTestMode.Block)
              .onClick(() => {
                this.handleThreadAgree().catch((err: Error) => {
                  Logger.error(TAG, `[ThreadPage] handleThreadAgree failed: ${err.message}`);
                });
              })
            }
            .width('100%')
            .margin({ top: 12 })
            .padding({ top: 10 })
            .border({ width: { top: BORDER_HAIRLINE }, color: $r('app.color.op_post_border') })
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 14, bottom: 12 })
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .backgroundColor($r('app.color.op_post_background'))
        .borderRadius(RADIUS_CARD)
        .border({ width: 0.75, color: $r('app.color.op_post_border') })
        .clip(true)
        .alignItems(HorizontalAlign.Start)
      }
      .margin({ top: 0, bottom: 14 })
    }
  }

  /**
   * 加载上一页按钮（hasPrev=true 时显示在列表头部）（H10 抽取：悬浮底栏/普通两分支共用，见 build() 两处调用）
   */
  @Builder
  LoadPrevButton() {
    // #72 加载上一页按钮（hasPrev=true 时显示在列表头部）
    if (this.hasPrev) {
      ListItem() {
        Row() {
          if (this.isLoadingPrevious) {
            LoadingView({ message: getResourceString($r('app.string.loading_previous')) })
              .height(40)
          } else {
            Text(getResourceString($r('app.string.btn_load_previous')))
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.themeState.accentText)
          }
        }
        .width('100%')
        .height(44)
        .justifyContent(FlexAlign.Center)
        .alignItems(VerticalAlign.Center)
        .hitTestBehavior(HitTestMode.Block)
        .onClick(() => {
          if (!this.isLoadingPrevious) {
            this.loadPreviousPage();
          }
        })
      }
      .margin({ top: 0, bottom: 10 })
    }
  }

  build() {
    // #194 HdsNavDestination titleBar 穿透式（Mode 2）：参考 HomePage
    // - titleBar 提供：返回按钮 + 吧头像/吧名 + 锚定更多菜单
    // - List clip(false) + cachedCount(_, true) 让内容穿透到 titleBar 下方做模糊
    // - #72 沉浸模式下 hideTitleBar(true) 隐藏 titleBar，保留纯净阅读
    HdsNavDestination() {
    Stack({ alignContent: Alignment.Bottom }) {
    if (this.threadFloatingBarState.value && !this.isImmersiveMode) {
      // 悬浮底栏模式：HdsTabs + 单 TabContent + 单 tabBar builder（单胶囊沉浸光感）
      // API 23 限制：双胶囊+沉浸光感不可兼得（需 API 24 barLayoutMode:HORIZONTAL），用户接受单胶囊方案
      HdsTabs({ controller: this.hdsTabController }) {
        TabContent() {
          Column() {
            if (this.errorMessage.length > 0 && this.postCount === 0) {
              ErrorView({
                message: this.errorMessage,
                onRetryClick: () => this.loadPosts(true).catch((err: Error) => {
                  Logger.error(TAG, `[ThreadPage] loadPosts retry failed: ${err.message}`);
                })
              })
                .layoutWeight(1)
            } else {
        this.PostList()
          }
        }
        .width('100%')
        .height('100%')
        .padding({ top: this.statusBarHeight + TITLE_BAR_HEIGHT, bottom: FLOATING_BAR_HEIGHT + FLOATING_BAR_BOTTOM_MARGIN + 8 })
        .backgroundColor($r('app.color.page_background'))
        .clip(false)
        }
        .width('100%')
        .height('100%')
        .tabBar(this.FloatingTabBar())
      }
      .barPosition(BarPosition.End)       // 页签栏放底部
      .barMode(BarMode.Fixed)              // 单 TabContent 等价于 Scrollable，用 Fixed 居中均分
      .scrollable(false)                  // 禁用左右滑动切换，避免手势拦截子 List
      .barHeight(FLOATING_BAR_HEIGHT)     // 胶囊高度
      .barOverlap(true)                   // 胶囊悬浮于内容之上
      .barFloatingStyle({                 // 悬浮样式 + 沉浸光感（#201 materialType=IMMERSIVE 真正沉浸光感材质，materialLevel 跟随用户设置）
        // barWidth 必填：单 TabContent 场景不配会渲染成中间圆球（参考 guide-snippets GeneralHomepage）
        // 用户反馈胶囊太短：从 312/312/500 增大到 360/360/560，让胶囊横向更长更易触摸
        barWidth: { smallWidth: 360, mediumWidth: 360, largeWidth: 560 },
        barSideMargin: FLOATING_BAR_SIDE_MARGIN,    // 左右各 32vp 留白让胶囊脱离屏幕边缘
        barBottomMargin: FLOATING_BAR_BOTTOM_MARGIN, // 上抬 20vp 离屏幕底部
        thermoCtrl: true,
        systemMaterialEffect: {
          materialType: MATERIAL_TYPE_IMMERSIVE,
          materialLevel: resolveMaterialLevel(this.materialLevelState.value)
        }
      })
      .width('100%')
      .height('100%')
    } else {
    Column() {
      if (this.errorMessage.length > 0 && this.postCount === 0) {
        ErrorView({
          message: this.errorMessage,
          onRetryClick: () => this.loadPosts(true).catch((err: Error) => {
            Logger.error(TAG, `[ThreadPage] loadPosts retry failed: ${err.message}`);
          })
        })
          .layoutWeight(1)
      } else {
        this.PostList()
      }

      // 底部回复栏：输入框 + 图片/@/表情
      // #72 沉浸模式下隐藏底部回复栏
      // #74 点击任意按钮均跳转到 ReplyPage（独立回帖页面，对齐 Android ReplyPage.kt）
      if (!this.isImmersiveMode) {
        Row() {
          // focusable(false)：底部 TextInput 仅作回复入口触发 bindSheet，
          // 不可获焦避免 sheet 关闭后焦点回落在 TextInput 上导致页面滚动到底部回复栏
          TextInput({ placeholder: $r('app.string.reply_hint'), text: $$this.replyText })
          .layoutWeight(1)
          .height(36)
          .borderRadius(18)
          .backgroundColor($r('app.color.input_background'))
          .fontSize(14)
          .fontColor($r('app.color.text_primary'))
          .placeholderColor($r('app.color.text_caption'))
          .padding({ left: 14, right: 14 })
          .focusable(false)
          .hitTestBehavior(HitTestMode.Block)
          .onClick(() => {
            this.openReplyBox();
          })
        Row() {
          Image($r('app.media.ic_image'))
            .width(20)
            .height(20)
            .fillColor($r('app.color.text_secondary'))
            // A5 图片优化：本地 SVG 图标
            .syncLoad(true)
            .interpolation(ImageInterpolation.Low)
        }
        .width(36)
        .height(36)
        .justifyContent(FlexAlign.Center)
        .hitTestBehavior(HitTestMode.Block)
        .margin({ left: 10 })
        .onClick(() => {
          this.openReplyBox(undefined, REPLY_MODE_IMAGE);
        })
        Row() {
          Image($r('app.media.ic_mention'))
            .width(20)
            .height(20)
            .fillColor($r('app.color.text_secondary'))
            // A5 图片优化：本地 SVG 图标
            .syncLoad(true)
            .interpolation(ImageInterpolation.Low)
        }
        .width(36)
        .height(36)
        .justifyContent(FlexAlign.Center)
        .hitTestBehavior(HitTestMode.Block)
        .margin({ left: 8 })
        .onClick(() => {
          this.openReplyBox(undefined, REPLY_MODE_MENTION);
        })
        Row() {
          Image($r('app.media.ic_emoji'))
            .width(20)
            .height(20)
            .fillColor($r('app.color.text_secondary'))
            // A5 图片优化：本地 SVG 图标
            .syncLoad(true)
            .interpolation(ImageInterpolation.Low)
        }
        .width(36)
        .height(36)
        .justifyContent(FlexAlign.Center)
        .hitTestBehavior(HitTestMode.Block)
        .margin({ left: 8 })
        .onClick(() => {
          this.openReplyBox(undefined, REPLY_MODE_EMOJI);
        })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 8, bottom: 8 })
      .backgroundColor($r('app.color.card_background'))
      .border({ width: { top: 0.5 }, color: $r('app.color.divider') })
      }
    }
    .width('100%')
    .height('100%')
    // #194 混合式：外层 Column padding top 避让状态栏 + titleBar（沉浸模式仅避让状态栏）
    .padding({ top: this.isImmersiveMode ? this.statusBarHeight : this.statusBarHeight + TITLE_BAR_HEIGHT })
    .backgroundColor($r('app.color.page_background'))
    }

    // 底部全屏回复浮层：零 bindSheet 键盘遮挡/手势冲突，紧贴软键盘上方
    if (this.showReplySheet) {
      Stack({ alignContent: Alignment.Bottom }) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor('rgba(0, 0, 0, 0.42)')
          .hitTestBehavior(HitTestMode.Block)
          .onClick(() => {
            this.closeReplyBox();
          })

        this.ReplySheetBuilder()
      }
      .width('100%')
      .height('100%')
      .expandSafeArea([SafeAreaType.KEYBOARD])
      .zIndex(999)
      .transition(TransitionEffect.OPACITY.animation({ duration: 180, curve: Curve.EaseOut }))
    }
    }
    .width('100%')
    .height('100%')
    }
    .titleBar({
      // #194 不设 enableComponentSafeArea，让内容穿透到 titleBar 下方（配合 clip(false) + cachedCount）
      // titleBar 的 GRADIENT_BLUR + ADAPTIVE 对穿透内容做模糊，避免不透明背景板遮挡
      content: {
        // 标题 mainTitle 设为空字符串，吧头像+吧名靠 stackBuilder 显示（对齐 ForumPage 写法）
        title: {
          mainTitle: ''
        },
        // stackBuilder：在 titleBar 上方叠加吧头像+吧名（箭头函数包装避免引用传递导致高度异常）
        stackBuilder: (): void => this.forumAvatarBuilder(),
        // #235 恢复 HDS titleBar.menu：获得标准沉浸光感圆形按钮（HDS 原生渲染）
        // 菜单从底部弹出（HDS 默认行为），6 项菜单：收藏/分享/只看楼主/排序/跳页/沉浸
        menu: {
          // maxCount=1 让所有 6 个菜单项都进入"更多"按钮（四个点），顶部只显示一个更多按钮
          // HDS 语义：maxCount 包含"更多"按钮本身，=1 表示显示 0 个直显图标 + 1 个更多按钮
          // 注意：maxCount=0 会让 HDS 不渲染整个 menu 区域（按钮整个消失），必须 >=1
          maxCount: 1,
          value: [{
            content: {
              // 收藏/取消收藏
              icon: $r('app.media.ic_star'),
              label: $r('app.string.menu_favorite'),
              isEnabled: true,
              action: () => {
                this.handleThreadFavorite().catch((err: Error) => {
                  Logger.error(TAG, `[ThreadPage] handleThreadFavorite failed: ${err.message}`);
                });
              }
            }
          }, {
            content: {
              // 分享
              icon: $r('app.media.ic_share'),
              label: $r('app.string.menu_share'),
              isEnabled: true,
              action: () => {
                this.handleThreadShare();
              }
            }
          }, {
            content: {
              // 只看楼主
              icon: $r('app.media.ic_mention'),
              label: $r('app.string.menu_see_lz'),
              isEnabled: true,
              action: () => {
                this.toggleOnlyAuthor();
              }
            }
          }, {
            content: {
              // 排序
              icon: $r('app.media.ic_sort'),
              label: $r('app.string.menu_sort'),
              isEnabled: true,
              action: () => {
                this.showSortMenu();
              }
            }
          }, {
            content: {
              // 跳页
              icon: $r('app.media.ic_chevron_right'),
              label: $r('app.string.menu_jump_page'),
              isEnabled: true,
              action: () => {
                this.showJumpPageDialog();
              }
            }
          }, {
            content: {
              // 沉浸模式
              icon: $r('app.media.ic_eye'),
              label: $r('app.string.menu_immersive'),
              isEnabled: true,
              action: () => {
                this.toggleImmersiveMode();
              }
            }
          }]
        }
      },
      style: {
        // #194 模式三：GRADIENT_BLUR 渐变模糊 + systemMaterialEffect 沉浸光感材质
        // scrollEffectType 控滚动时模糊渐变，systemMaterialEffect 控玻璃材质（光晕穿透/扭曲）
        // #201 materialType=IMMERSIVE 真正沉浸光感材质（之前 ADAPTIVE 跟随系统策略导致部分设备不渲染）
        // materialLevel 跟随用户设置（SettingsPage 修改后自动响应）
        scrollEffectOpts: {
          enableScrollEffect: true,
          scrollEffectType: ScrollEffectType.GRADIENT_BLUR
        },
        systemMaterialEffect: {
          materialType: MATERIAL_TYPE_IMMERSIVE,
          materialLevel: resolveMaterialLevel(this.materialLevelState.value)
        },
        // menu 图标颜色绑定主题色（对齐 ForumPage 写法）
        originalStyle: {
          contentStyle: { menuStyle: { iconColor: this.themeState.primary } }
        },
        scrollEffectStyle: {
          contentStyle: { menuStyle: { iconColor: this.themeState.primary } }
        }
      },
      // 避让状态栏：setWindowLayoutFullScreen(true) 全屏模式下 titleBar 默认不避让状态栏
      avoidLayoutSafeArea: true
    })
    .bindToScrollable([this.scroller])
    // #72 沉浸模式隐藏 titleBar，保留纯净阅读（动态绑定 isImmersiveMode）
    .hideTitleBar(this.isImmersiveMode)
    .backgroundColor($r('app.color.page_background'))
    .onBackPressed(() => {
      if (this.showReplySheet) {
        this.closeReplyBox();
        return true;
      }
      return false;
    })
  }
}

/**
 * #72 跳转楼层对话框（对齐 Android PromptDialog）
 * 输入页码后调用 onConfirm 回调跳转
 */
@CustomDialog
struct JumpPageDialog {
  currentPage: number = 1;
  totalPage: number = 1;
  onConfirm: (page: number) => void = () => {};
  @State inputPage: string = '';
  controller: CustomDialogController;

  build() {
    Column() {
      Text(getResourceString($r('app.string.title_jump_page')))
        .fontSize(18)
        .fontWeight(600)
        .fontColor($r('app.color.text_primary'))
        .margin({ bottom: 12 })

      Text(getResourceString($r('app.string.tip_jump_page', this.currentPage, this.totalPage)))
        .fontSize(14)
        .fontColor($r('app.color.text_caption'))
        .margin({ bottom: 16 })

      TextInput({ placeholder: getResourceString($r('app.string.jump_page_hint')), text: $$this.inputPage })
        .type(InputType.Number)
        .height(40)
        .borderRadius(8)
        .backgroundColor($r('app.color.input_background'))
        .fontSize(14)
        .fontColor($r('app.color.text_primary'))
        .placeholderColor($r('app.color.text_caption'))
        .padding({ left: 12, right: 12 })
        .margin({ bottom: 20 })

      Row() {
        Button(getResourceString($r('app.string.cancel_button')))
          .fontSize(14)
          .fontColor($r('app.color.text_secondary'))
          .backgroundColor($r('app.color.input_background'))
          .layoutWeight(1)
          .height(38)
          .borderRadius(8)
          .onClick(() => {
            this.controller.close();
          })
          .margin({ right: 8 })

        Button(getResourceString($r('app.string.confirm')))
          .fontSize(14)
          .fontColor($r('app.color.white'))
          .backgroundColor($r('app.color.primary'))
          .layoutWeight(1)
          .height(38)
          .borderRadius(8)
          .onClick(() => {
            const page: number = Number(this.inputPage);
            if (page > 0) {
              this.onConfirm(page);
            }
            this.controller.close();
          })
      }
      .width('100%')
    }
    .padding({ left: 24, right: 24, top: 20, bottom: 20 })
    // #296 应用级沉浸光感开启后 Dialog 背景由系统材质接管，移除自绘 backgroundColor/borderRadius 避免叠加
  }
}
