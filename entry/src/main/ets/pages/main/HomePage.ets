// 主页（"主页"tab）
// 展示当前账号关注的贴吧列表（issue #48 切片1）
// 数据来源：TiebaAPI.getFollowForums（/c/f/forum/forumGuide）
// 点击吧项跳转 ForumPage 查看该吧帖子
// #194 HdsNavDestination titleBar 沉浸光感材质（GRADIENT_BLUR + ADAPTIVE）+ bindToScrollable 联动滚动模糊

import { HdsNavDestination, ScrollEffectType } from '@kit.UIDesignKit';
import { TiebaAPI, SignAllProgress } from '../../api/TiebaAPI';
import { SelfFollowForum } from '../../model/ForumModels';
import { LoginState, connectLogin, ImageLoadTypeState, IsWifiState, ForumsNeedRefreshState, HomeListModeState, MaterialLevelState, connectImageLoadType, connectIsWifi, connectForumsNeedRefresh, connectHomeListMode, connectMaterialLevel, HOME_LIST_MODE_SINGLE, HOME_LIST_MODE_DOUBLE_FULL, HOME_LIST_MODE_DOUBLE_COMPACT, RecentForumsState, MainTabRefreshState, connectRecentForums, connectMainTabRefresh, FilterRecentFollowedState, connectFilterRecentFollowed, ExpandRecentForumsState, connectExpandRecentForums } from '../../model/AppStorageV2Models';
import { MATERIAL_TYPE_IMMERSIVE, resolveMaterialLevel } from '../../theme/MaterialUtil';
import { LoadingView } from '../../components/LoadingView';
import { ErrorView } from '../../components/ErrorView';
import { EmptyView } from '../../components/EmptyView';
import { BaseViewModel, FetchDataResult } from '../../viewmodel/BaseViewModel';
import { CommonDataSource } from '../../utils/CommonDataSource';
import { getResourceString } from '../../utils/ResourceUtil';
import { dedupeByKey, formatCount } from '../../utils/FormatUtil';
import { shouldLoad } from '../../utils/ImageLoadUtil';
import { connectTheme, ThemeState } from '../../theme/ThemeManager';
import { RADIUS_CARD, RADIUS_PILL, BORDER_HAIRLINE } from '../../theme/DesignTokens';
import { VibratorUtil } from '../../utils/VibratorUtil';
import { RouterUtil } from '../../utils/RouterUtil';
import { getStatusBarHeight } from '../../utils/StatusBarUtil';
import { RecentForumHistory, RecentForumItem, filterRecentForums, RECENT_FORUMS_DEFAULT_LIMIT, RECENT_FORUMS_MAX_STORED } from '../../utils/RecentForumHistory';
import { AppStorageManager } from '../../data/AppStorage';
import { BooleanPrefs } from '../../data/PreferenceKeys';

import { Logger } from '../../utils/Logger';

const TAG: string = 'HomePage';

interface DeleteDialogResult {
  index: number;
}

/**
 * 主页 ViewModel：关注贴吧列表
 * 调用 TiebaAPI.getFollowForums（web 端 /c/f/forum/forumGuide）
 */
class HomeForumsViewModel extends BaseViewModel<SelfFollowForum> {
  // 每页拉取吧数量（对齐 aiotieba 默认 rn）
  private static readonly PAGE_SIZE: number = 20;

  protected async fetchData(page: number, isRefresh: boolean): Promise<FetchDataResult<SelfFollowForum>> {
    return await TiebaAPI.getFollowForums(page, HomeForumsViewModel.PAGE_SIZE);
  }
}

// #194 HdsNavDestination titleBar 高度（mini 模式约 48vp），用于内容区顶部占位避让
const TITLE_BAR_HEIGHT: number = 48;

@ComponentV2
export struct HomePage {
  private viewModel: HomeForumsViewModel = new HomeForumsViewModel();
  private dataSource: CommonDataSource<SelfFollowForum> = new CommonDataSource<SelfFollowForum>();
  // #194 滚动器，绑定到 HdsNavDestination.bindToScrollable 实现 titleBar 滚动动态模糊
  private scroller: Scroller = new Scroller();
  // #194 状态栏高度（vp），aboutToAppear 中通过 getStatusBarHeight 获取
  // 用于内容区顶部 Blank 占位高度，让初始内容不顶到状态栏
  @Local statusBarHeight: number = 36;

  @Local forumCount: number = 0;
  @Local isLoading: boolean = false;
  @Local isRefreshing: boolean = false;
  @Local hasMore: boolean = true;
  @Local errorMessage: string = '';
  @Local searchKeyword: string = '';
  // #81 图片加载策略：通过 AppStorageV2 共享，SettingsPage 修改后自动响应
  @Local imageLoadTypeState: ImageLoadTypeState = connectImageLoadType();
  @Local isWifiState: IsWifiState = connectIsWifi();
  // 签到中的吧 fname（用于按钮 loading 态防抖，避免连点），对齐 FollowForumsPage 实现
  @Local signingForumName: string = '';
  @Local isSigningAllForums: boolean = false;
  @Local signAllTotal: number = 0;
  @Local signAllCompleted: number = 0;
  @Local signAllCurrentName: string = '';
  @Local signAllDoneBanner: string = '';
  private signAllDoneTimer: number = -1;
  private isDestroyed: boolean = false;
  // 吧列表排序方式：true=按等级降序（默认），false=按吧名字母序
  @Local forumSortByLevel: boolean = true;
  // 关注吧变更标记：ForumPage 关注/取消关注成功后写入 AppStorageV2 触发本页自动刷新
  // 用 number 时间戳作为值，@Monitor 检测变化即触发刷新，避免布尔值重复设置不触发的问题
  @Local forumsNeedRefreshState: ForumsNeedRefreshState = connectForumsNeedRefresh();
  @Local themeState: ThemeState = connectTheme();
  // #201 沉浸光感材质强度档位（与 MainPage 共享，SettingsPage 修改后自动响应）
  @Local materialLevelState: MaterialLevelState = connectMaterialLevel();
  // #234 首页列表展示模式（0=单列/1=双列完整/2=双列精简，AppStorageV2 全局共享，SettingsPage 修改后自动响应）
  @Local homeListModeState: HomeListModeState = connectHomeListMode();
  @Local recentForumsState: RecentForumsState = connectRecentForums();
  @Local filterRecentFollowedState: FilterRecentFollowedState = connectFilterRecentFollowed();
  @Local expandRecentForumsState: ExpandRecentForumsState = connectExpandRecentForums();
  @Local isRecentForumsExpanded: boolean = false;
  private allRecentForums: RecentForumItem[] = [];
  @Local mainTabRefreshState: MainTabRefreshState = connectMainTabRefresh();
  @Local recentForums: RecentForumItem[] = [];
  @Local loginState: LoginState = connectLogin();
  private pendingForumsRefresh: boolean = false;

  // Toast 提示 helper（API 12+ 推荐用 UIContext.getPromptAction()）
  private showToast(message: string): void {
    this.getUIContext().getPromptAction().showToast({ message });
  }

  aboutToAppear(): void {
    // #203 注入 DataSource 引用，供 BaseViewModel 内存压力时自动 clearCache
    this.viewModel.setDataSource(this.dataSource);

    // 性能优化：首屏请求优先零延迟触发，避免被状态栏高度与历史记录文件 I/O 串行阻塞
    // H05：登录态由 StartupTask_Bduss 统一判定写入 LoginState，页面不再回填凭证；
    // 启动任务晚于 aboutToAppear 时由 @Monitor('loginState.value') 自动触发首屏加载
    if (this.loginState.value) {
      this.loadForums(true).catch((err: Error) => {
        Logger.error(TAG, `[HomePage] loadForums failed: ${err.message}`);
      });
    }

    // 并行读取状态栏高度与最近浏览记录，不阻塞主列表网络请求
    getStatusBarHeight(this.getUIContext()).then((height: number) => {
      this.statusBarHeight = height;
    }).catch((err: Error) => {
      Logger.error(TAG, `[HomePage] getStatusBarHeight failed: ${(err as Error).message}`);
    });

    const storage: AppStorageManager = AppStorageManager.getInstance();
    Promise.all([
      storage.getBoolean(BooleanPrefs.SHOW_RECENT_FORUMS.key, false),
      storage.getBoolean(BooleanPrefs.FILTER_RECENT_FOLLOWED_FORUMS.key, false),
      storage.getBoolean(BooleanPrefs.EXPAND_RECENT_FORUMS.key, false)
    ]).then((results: boolean[]) => {
      this.recentForumsState.value = results[0];
      this.filterRecentFollowedState.value = results[1];
      this.expandRecentForumsState.value = results[2];
      this.isRecentForumsExpanded = results[2];
      if (results[0]) {
        RecentForumHistory.load(RECENT_FORUMS_MAX_STORED).then((items: RecentForumItem[]) => {
          this.allRecentForums = items;
          this.updateDisplayRecentForums();
        }).catch((err: Error) => {
          Logger.error(TAG, `[HomePage] RecentForumHistory.load failed: ${err.message}`);
        });
      }
    }).catch((err: Error) => {
      Logger.error(TAG, `[HomePage] preferences read failed: ${(err as Error).message}`);
    });
  }

  aboutToDisappear(): void {
    this.isDestroyed = true;
    if (this.signAllDoneTimer >= 0) {
      clearTimeout(this.signAllDoneTimer);
      this.signAllDoneTimer = -1;
    }
    // #203 清理 ViewModel 持有的 DataSource 引用，防止 ViewModel 被全局缓存时引用泄漏
    this.viewModel.setDataSource(null);
  }

  async loadForums(isRefresh: boolean = false): Promise<void> {
    if (!this.loginState.value) {
      this.dataSource.setData([]);
      this.forumCount = 0;
      this.isLoading = false;
      this.isRefreshing = false;
      this.errorMessage = '';
      return;
    }
    try {
      await this.viewModel.loadData(isRefresh);
      this.syncState();
    } finally {
      if (this.pendingForumsRefresh) {
        this.pendingForumsRefresh = false;
        // 仅在当前加载失败（报错）或数据为空时，才在后台就绪后自动重试；
        // 若当前已经成功加载出数据，则无需重复拉取，避免首屏二次刷新闪烁
        if (this.errorMessage.length > 0 || this.forumCount === 0) {
          this.loadForums(true).catch((err: Error) => {
            Logger.error(TAG, `[HomePage] pending loadForums retry failed: ${err.message}`);
          });
        }
      }
    }
  }

  private syncState(): void {
    const paginationData = this.viewModel.paginationData;
    const loadingState = this.viewModel.loadingState;

    // issue #39：刷新用 setData 全量替换，loadMore 用 appendData 增量追加
    if (this.viewModel.lastOpWasRefresh) {
      // 刷新时先排序再 setData，保证列表按当前排序方式展示
      this.dataSource.setData(this.sortForums(paginationData.dataList));
      // #287 双列精简模式欠屏补偿：紧凑卡片约 50vp/行，首页 20 条（10 行）可能不足一屏，
      // 无法滚动导致 onReachEnd 永不触发，列表停在第 20 条。刷新后若仍有更多则自动补载一页；
      // 补载走 loadMore 分支不递归（仅刷新分支触发），终止条件为 hasMore=false
      if (this.homeListModeState.value === HOME_LIST_MODE_DOUBLE_COMPACT
        && paginationData.hasMore && paginationData.dataList.length > 0) {
        this.loadForums(false).catch((err: Error) => {
          Logger.error(TAG, `[HomePage] compact underfill prefetch failed: ${err.message}`);
        });
      }
    } else {
      // loadMore：追加新数据后全量重排（关注吧列表数据量小，全量 diff 性能可接受）
      // #287 追加前按 fid 去重，防止服务端跨页重复返回造成 LazyForEach key 冲突
      const fresh: SelfFollowForum[] = dedupeByKey(
        this.dataSource.getAllData(),
        this.viewModel.lastAddedList,
        (forum: SelfFollowForum): number => forum.fid
      );
      this.dataSource.appendData(fresh);
      const sorted: SelfFollowForum[] = this.sortForums(this.dataSource.getAllData());
      this.dataSource.setData(sorted);
    }
    this.forumCount = this.dataSource.totalCount();
    this.hasMore = paginationData.hasMore;
    this.isLoading = loadingState.isLoading;
    this.isRefreshing = loadingState.isRefreshing;
    this.errorMessage = loadingState.error;
    if (this.filterRecentFollowedState.value) {
      this.updateDisplayRecentForums();
    }
  }

  /**
   * 对 dataSource 内部数据按当前排序方式重新排序并刷新
   * forumSortByLevel=true：按 level 降序（高等级在前）
   * forumSortByLevel=false：按 fname 字母序升序
   */
  applyForumSort(): void {
    const sorted: SelfFollowForum[] = this.sortForums(this.dataSource.getAllData());
    this.dataSource.setData(sorted);
  }

  /**
   * 排序论坛数组（返回新数组，不改原数组）
   * @param forums 待排序数组
   * @return 排序后的新数组
   */
  private sortForums(forums: SelfFollowForum[]): SelfFollowForum[] {
    const result: SelfFollowForum[] = forums.slice();
    if (this.forumSortByLevel) {
      // 按等级降序：高等级在前，等级相同按吧名字母序兜底
      result.sort((a: SelfFollowForum, b: SelfFollowForum) => {
        if (a.level !== b.level) {
          return b.level - a.level;
        }
        return a.fname.localeCompare(b.fname);
      });
    } else {
      // 按吧名字母序升序
      result.sort((a: SelfFollowForum, b: SelfFollowForum) => {
        return a.fname.localeCompare(b.fname);
      });
    }
    return result;
  }

  onReachEnd(): void {
    if (!this.loginState.value) {
      return;
    }
    if (this.viewModel.canLoadMore()) {
      // onReachEnd 回调不处理 async 返回值，需 catch 避免 unhandled rejection
      this.loadForums(false).catch((err: Error) => {
        Logger.error(TAG, `[HomePage] onReachEnd loadForums failed: ${err.message}`);
      });
    }
  }

  /**
   * AppStorageV2 'forumsNeedRefresh' 标记变化回调（issue #2 首页刷新）
   * ForumPage 关注/取消关注成功后会写入时间戳，本方法监听到变化即触发刷新
   * 跳过初值 0，避免组件首次 aboutToAppear 时重复加载
   * #193 P2 @Monitor 方法签名要求 monitor: IMonitor 参数，但本方法未使用该参数，
   * 用 _monitor 前缀表示有意未使用（对齐 MainPage.onAppLinkingTidChange 模式）
   */
  @Monitor('forumsNeedRefreshState.value')
  onForumsNeedRefresh(_monitor: IMonitor): void {
    if (this.forumsNeedRefreshState.value === 0 || !this.loginState.value) {
      return;
    }
    if (this.isLoading) {
      this.pendingForumsRefresh = true;
      return;
    }
    this.loadForums(true).catch((err: Error) => {
      Logger.error(TAG, `[HomePage] onForumsNeedRefresh loadForums failed: ${err.message}`);
    });
  }

  @Monitor('loginState.value')
  onBdussChange(_monitor: IMonitor): void {
    if (this.loginState.value) {
      this.loadForums(true).catch((err: Error) => {
        Logger.error(TAG, `[HomePage] onBdussChange loadForums failed: ${err.message}`);
      });
    } else {
      this.dataSource.setData([]);
      this.forumCount = 0;
      this.isLoading = false;
      this.isRefreshing = false;
      this.errorMessage = '';
    }
  }

  @Monitor('mainTabRefreshState.requestId')
  onMainTabRefresh(_monitor: IMonitor): void {
    if (this.mainTabRefreshState.targetIndex !== 0) {
      return;
    }
    if (!this.loginState.value) {
      return;
    }
    this.isRefreshing = true;
    this.loadForums(true).then(() => {
      if (this.errorMessage.length > 0) {
        this.showToast(this.errorMessage);
      }
    }).catch((err: Error) => {
      this.showToast(err.message);
    });
  }

  @Monitor('recentForumsState.value')
  onRecentForumsStateChange(_monitor: IMonitor): void {
    if (this.recentForumsState.value && this.allRecentForums.length === 0) {
      RecentForumHistory.load(RECENT_FORUMS_MAX_STORED).then((items: RecentForumItem[]) => {
        this.allRecentForums = items;
        this.updateDisplayRecentForums();
      }).catch((err: Error) => {
        Logger.error(TAG, `[HomePage] RecentForumHistory.load failed: ${err.message}`);
      });
    } else {
      this.updateDisplayRecentForums();
    }
  }

  @Monitor('filterRecentFollowedState.value')
  onFilterRecentFollowedChange(_monitor: IMonitor): void {
    this.updateDisplayRecentForums();
  }

  @Monitor('expandRecentForumsState.value')
  onExpandRecentForumsPrefChange(_monitor: IMonitor): void {
    this.isRecentForumsExpanded = this.expandRecentForumsState.value;
    this.updateDisplayRecentForums();
  }

  private updateDisplayRecentForums(): void {
    if (!this.recentForumsState.value) {
      this.recentForums = [];
      return;
    }
    const followedSet: Set<string> = new Set<string>();
    if (this.filterRecentFollowedState.value) {
      const allForums: SelfFollowForum[] = this.dataSource.getAllData();
      for (let i = 0; i < allForums.length; i++) {
        followedSet.add(allForums[i].fname);
      }
    }
    const limit: number = this.isRecentForumsExpanded
      ? RECENT_FORUMS_MAX_STORED
      : RECENT_FORUMS_DEFAULT_LIMIT;
    this.recentForums = filterRecentForums(
      this.allRecentForums,
      followedSet,
      this.filterRecentFollowedState.value,
      limit
    );
  }

  private toggleRecentForumsExpand(): void {
    VibratorUtil.light();
    this.isRecentForumsExpanded = !this.isRecentForumsExpanded;
    this.expandRecentForumsState.value = this.isRecentForumsExpanded;
    AppStorageManager.getInstance().setBoolean(BooleanPrefs.EXPAND_RECENT_FORUMS.key, this.isRecentForumsExpanded).catch((err: Error) => {
      Logger.error(TAG, `[HomePage] save expandRecentForums failed: ${err.message}`);
    });
    this.updateDisplayRecentForums();
  }

  /**
   * 下拉刷新回调（issue #2 首页刷新）
   * Refresh 组件 onRefreshing 触发，加载完成后置 isRefreshing=false
   */
  onRefresh(): void {
    // #121 触感反馈：下拉刷新触发轻震动
    VibratorUtil.light();
    if (!this.loginState.value) {
      this.isRefreshing = false;
      return;
    }
    this.loadForums(true).catch((err: Error) => {
      Logger.error(TAG, `[HomePage] onRefresh loadForums failed: ${err.message}`);
    });
  }

  navigateToLogin(): void {
    RouterUtil.push(RouterUtil.ROUTE_LOGIN_PAGE);
  }

  /**
   * 签到（issue 功能4，对齐 FollowForumsPage.handleSignForum）
   * 成功后直接修改 forum.isSigned = true，@ObservedV2 + @Trace 自动触发 ForumItem 局部刷新
   * 不需要创建新实例替换，避免 LazyForEach keyGenerator=fid 不变导致复用旧实例
   */
  async handleSignForum(forum: SelfFollowForum): Promise<void> {
    if (!this.loginState.value) {
      this.showToast(getResourceString($r('app.string.home_login_required')));
      return;
    }
    // 防抖：已签到或签到进行中时直接返回
    if (forum.isSigned || this.signingForumName.length > 0) {
      return;
    }
    this.signingForumName = forum.fname;
    // #121 触感反馈：签到属于强调交互，触发重震动
    VibratorUtil.heavy();
    try {
      await TiebaAPI.signForum(forum.fname, forum.fid);
      // 签到成功：直接修改原实例的 isSigned 字段并精准通知对应索引刷新
      forum.isSigned = true;
      this.markForumsSigned([forum.fid]);
      this.showToast(getResourceString($r('app.string.sign_success')));
    } catch (err) {
      const msg: string = (err as Error).message || getResourceString($r('app.string.sign_failed'));
      this.showToast(msg);
    } finally {
      this.signingForumName = '';
    }
  }

  /** 点击吧项跳转 ForumPage 查看该吧帖子 */
  navigateToForum(forumName: string): void {
    if (forumName.length === 0) {
      Logger.warn(TAG, `[HomePage] empty forumName, skip navigation`);
      return;
    }
    // 从 dataSource 查找吧头像（已关注吧列表含 avatar 字段），传入 ForumPage 避免 FrsPage 不返回 avatar 的问题
    let avatar: string = '';
    const allForums: SelfFollowForum[] = this.dataSource.getAllData();
    for (let i = 0; i < allForums.length; i++) {
      if (allForums[i].fname === forumName) {
        avatar = allForums[i].avatar;
        break;
      }
    }
    const recentForum: RecentForumItem = new RecentForumItem(0, forumName, avatar);
    RecentForumHistory.save(recentForum).then(() => {
      this.allRecentForums = [recentForum, ...this.allRecentForums.filter((item: RecentForumItem) => item.name !== forumName)].slice(0, RECENT_FORUMS_MAX_STORED);
      if (this.recentForumsState.value) {
        this.updateDisplayRecentForums();
      }
    }).catch((err: Error) => {
      Logger.error(TAG, `[HomePage] save recent forum failed: ${err.message}`);
    });
    // H12 吧内路由收敛：完整版开关分支统一在 RouterUtil.pushForum
    RouterUtil.pushForum(forumName, avatar);
  }

  /** 右上角"搜索"图标：直接跳转搜索页 */
  navigateToSearch(): void {
    // #121 触感反馈：搜索按钮点击触发轻震动
    VibratorUtil.light();
    // #165 路由迁移：router.pushUrl → RouterUtil.push
    RouterUtil.push(RouterUtil.ROUTE_SEARCH_PAGE);
  }

  /** 点击"设置"图标跳转设置页 */
  // #162 [A4-S2] SettingsPage 已迁移到 Navigation 栈，改用 RouterUtil.push
  navigateToSettings(): void {
    // #194 触感反馈：设置按钮点击触发轻震动
    VibratorUtil.light();
    RouterUtil.push(RouterUtil.ROUTE_SETTINGS_PAGE);
  }

  /**
   * #194 切换吧列表排序方式（按等级/按名称）
   * titleBar menu 排序按钮点击回调，切换后立即重排并 Toast 提示
   */
  toggleForumSort(): void {
    VibratorUtil.light();
    this.forumSortByLevel = !this.forumSortByLevel;
    this.applyForumSort();
    const tip: string = getResourceString(
      this.forumSortByLevel ? $r('app.string.sort_by_level') : $r('app.string.sort_by_name')
    );
    this.showToast(tip);
  }

  /**
   * 将指定 fid 列表在当前数据源中即时标记为已签到并精准通知 LazyForEach 局部刷新，
   * 无需整表重建或等待用户手动下拉刷新。
   */
  private markForumsSigned(fids: number[]): void {
    if (fids.length === 0) {
      return;
    }
    const signedFidSet: Set<number> = new Set<number>(fids);
    const allForums: SelfFollowForum[] = this.dataSource.getAllData();
    for (let i: number = 0; i < allForums.length; i++) {
      if (signedFidSet.has(allForums[i].fid) && !allForums[i].isSigned) {
        allForums[i].isSigned = true;
        this.dataSource.notifyDataChange(i);
      }
    }
  }

  private scheduleClearSignAllDoneBanner(): void {
    if (this.signAllDoneTimer >= 0) {
      clearTimeout(this.signAllDoneTimer);
    }
    this.signAllDoneTimer = setTimeout(() => {
      this.signAllDoneTimer = -1;
      if (!this.isDestroyed) {
        this.getUIContext()?.animateTo({ duration: 220, curve: Curve.EaseOut }, () => {
          this.signAllDoneBanner = '';
        });
      }
    }, 2600);
  }

  async signAllForums(): Promise<void> {
    if (!this.loginState.value) {
      this.showToast(getResourceString($r('app.string.home_login_required')));
      return;
    }
    if (this.isSigningAllForums) {
      return;
    }
    if (this.signAllDoneTimer >= 0) {
      clearTimeout(this.signAllDoneTimer);
      this.signAllDoneTimer = -1;
    }
    this.signAllDoneBanner = '';
    this.signAllTotal = 0;
    this.signAllCompleted = 0;
    this.signAllCurrentName = '';
    this.isSigningAllForums = true;
    VibratorUtil.heavy();
    try {
      const result = await TiebaAPI.signAllFollowForums((progress: SignAllProgress) => {
        if (this.isDestroyed) {
          return;
        }
        // 逐批/逐吧实时同步已签到状态，UI 立即可见变化
        this.markForumsSigned(progress.newlySignedFids);
        this.signAllTotal = progress.totalCount;
        this.signAllCompleted = progress.completedCount;
        this.signAllCurrentName = progress.currentForumName;
      });
      if (this.isDestroyed) {
        return;
      }
      // 兜底同步服务端所有已签到吧（含原本已签与本次新签），确保无需手动刷新
      const allSignedFids: number[] = result.alreadySignedFids.concat(result.signedFids);
      this.markForumsSigned(allSignedFids);

      let message: string = '';
      if (result.totalCount === 0) {
        message = getResourceString($r('app.string.sign_all_already_complete'));
      } else if (result.failedCount > 0) {
        message = getResourceString($r('app.string.sign_all_partial', result.signedCount.toString(),
          result.totalCount.toString(), result.failedCount.toString()));
      } else {
        message = getResourceString($r('app.string.sign_all_complete', result.signedCount.toString(),
          result.totalCount.toString()));
      }
      this.signAllDoneBanner = message;
      this.scheduleClearSignAllDoneBanner();
      this.showToast(message);
    } catch (err) {
      if (!this.isDestroyed) {
        this.showToast(getResourceString($r('app.string.sign_all_failed', (err as Error).message)));
      }
    } finally {
      if (!this.isDestroyed) {
        this.isSigningAllForums = false;
      }
    }
  }

  /** 一键签到顶部实时进度/完成提示横幅 */
  @Builder
  SignAllStatusBanner() {
    if (this.isSigningAllForums) {
      Column({ space: 6 }) {
        Row({ space: 8 }) {
          LoadingProgress()
            .width(16)
            .height(16)
            .color(this.themeState.accentText)
          Text(
            this.signAllTotal > 0
              ? (this.signAllCurrentName.length > 0
                ? getResourceString($r('app.string.sign_all_progress_with_name',
                  this.signAllCompleted, this.signAllTotal, this.signAllCurrentName))
                : getResourceString($r('app.string.sign_all_progress',
                  this.signAllCompleted, this.signAllTotal)))
              : getResourceString($r('app.string.sign_all_starting'))
          )
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        if (this.signAllTotal > 0) {
          Progress({
            value: this.signAllCompleted,
            total: Math.max(1, this.signAllTotal),
            type: ProgressType.Linear
          })
            .width('100%')
            .height(3)
            .color(this.themeState.accentText)
            .backgroundColor($r('app.color.comment_surface_border'))
        }
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 10, bottom: 10 })
      .backgroundColor($r('app.color.comment_surface'))
      .borderRadius(RADIUS_CARD)
      .border({ width: BORDER_HAIRLINE, color: $r('app.color.comment_surface_border') })
      .transition(TransitionEffect.OPACITY.animation({ duration: 180, curve: Curve.EaseOut }))
    } else if (this.signAllDoneBanner.length > 0) {
      Row({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
          .fontSize(16)
          .fontColor([$r('app.color.success')])
        Text(this.signAllDoneBanner)
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.success'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 9, bottom: 9 })
      .backgroundColor($r('app.color.success_light'))
      .borderRadius(RADIUS_CARD)
      .alignItems(VerticalAlign.Center)
      .transition(TransitionEffect.OPACITY.animation({ duration: 180, curve: Curve.EaseOut }))
    }
  }

  build() {
    // #194 HdsNavDestination + titleBar 沉浸光感材质（GRADIENT_BLUR + ADAPTIVE）
    // titleBar 配置渐变模糊 + 自适应材质，bindToScrollable 绑定 List Scroller 联动滚动模糊
    // enableComponentSafeArea: true 让内容区自动避让 titleBar
    // cachedCount(10, true) 第二个参数 true 防止列表穿透到 titleBar 下方后消失
    HdsNavDestination() {
      Column() {
        if (!this.loginState.value) {
          // 未登录态：登录引导（对齐 FavoritePage / MessagePage 规范）
          Column() {
            Image($r('app.media.ic_home'))
              .width(64)
              .height(64)
              .fillColor($r('app.color.text_caption'))
              .opacity(0.4)
              .margin({ bottom: 16 })
              .syncLoad(true)
              .interpolation(ImageInterpolation.Low)
            Text($r('app.string.home_login_required'))
              .fontSize(14)
              .fontColor($r('app.color.text_secondary'))
              .margin({ bottom: 12 })
            Text($r('app.string.login_button'))
              .fontSize(14)
              .fontColor(this.themeState.primary)
              .padding({ left: 24, right: 24, top: 8, bottom: 8 })
              .border({ width: 1, color: this.themeState.primary, radius: 20 })
              .onClick(() => this.navigateToLogin())
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
        } else if (this.errorMessage.length > 0 && this.forumCount === 0) {
          ErrorView({
            message: this.errorMessage,
            onRetryClick: () => this.loadForums(true).catch((err: Error) => {
              Logger.error(TAG, `[HomePage] loadForums retry failed: ${err.message}`);
            })
          })
            .layoutWeight(1)
        } else if (this.forumCount === 0 && !this.isLoading) {
          // #297 空状态：EmptyView 组件（柔光圆底衬 + 文档矢量符号 + 文案）替换裸文本
          EmptyView({ message: $r('app.string.follow_forums_empty') })
            .layoutWeight(1)
        } else {
          // 一键签到顶部实时进度/结果条（放在 Refresh 外层，不随列表滚动丢失视觉反馈）
          if (this.isSigningAllForums || this.signAllDoneBanner.length > 0) {
            Column() {
              this.SignAllStatusBanner()
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 6, bottom: 4 })
          }

          // #194 混合式：外层 Column padding top 避让 titleBar，Refresh clip(false) 让内容穿透
          Refresh({ refreshing: $$this.isRefreshing }) {
            if (this.homeListModeState.value === HOME_LIST_MODE_DOUBLE_FULL) {
              // #234 双列完整模式：Grid + 完整 FeedCard（头像 + 吧名 + Lv + 签到按钮）
              // 每个卡片独立圆角，左右两列并排，列间距 12vp
              // #194 Grid 绑定 this.scroller，与 List 共用（条件渲染同一时间只存在一个）
              Grid(this.scroller) {
                if (this.recentForumsState.value && this.recentForums.length > 0) {
                  GridItem() {
                    this.RecentForumsBuilder()
                  }
                  .columnStart(0)
                  .columnEnd(1)
                }
                LazyForEach(this.dataSource, (forum: SelfFollowForum) => {
                  GridItem() {
                    ForumItem({
                      forum: forum,
                      themeState: this.themeState,
                      imageLoadType: this.imageLoadTypeState.value,
                      isWifi: this.isWifiState.value,
                      signingForumName: this.signingForumName,
                      isSigningAll: this.isSigningAllForums,
                      listMode: HOME_LIST_MODE_DOUBLE_FULL,
                      onSignClick: (f: SelfFollowForum) => {
                        this.handleSignForum(f).catch((err: Error) => {
                          Logger.error(TAG, `[HomePage] handleSignForum failed: ${err.message}`);
                        });
                      },
                      onItemClick: (fname: string) => this.navigateToForum(fname)
                    })
                  }
                }, (forum: SelfFollowForum) => `${forum.fid}`)

                if (this.isLoading && this.forumCount > 0) {
                  GridItem() {
                    LoadingView({ message: getResourceString($r('app.string.loading_more')) })
                      .height(60)
                      .width('100%')
                  }
                }
              }
              .columnsTemplate('1fr 1fr')
              .columnsGap(12)
              .rowsGap(12)
              // #194 混合式：padding top 改为小值（避让已由外层 Column padding top 处理）
              // bottom 避让悬浮 TabBar（barHeight 64 + barBottomMargin 20 = 84vp），确保最后一项可点击
              .padding({ top: 8, left: 16, right: 16, bottom: 84 })
              .scrollBar(BarState.Off)
              .edgeEffect(EdgeEffect.Spring)
              .cachedCount(4, true)
              // #194 clip(false) 让内容穿透到 titleBar 下方，titleBar 对穿透内容做模糊
              .clip(false)
              // #194 backgroundColor 让穿透区域有内容背景色，避免 titleBar 下方显示灰色遮罩
              .backgroundColor($r('app.color.page_background'))
              .onReachEnd(() => this.onReachEnd())
            } else if (this.homeListModeState.value === HOME_LIST_MODE_DOUBLE_COMPACT) {
              // #234 双列精简模式：Grid + 紧凑卡片（仅显示 Lv 标签 + 吧名 + 已签到角标）
              Grid(this.scroller) {
                if (this.recentForumsState.value && this.recentForums.length > 0) {
                  GridItem() {
                    this.RecentForumsBuilder()
                  }
                  .columnStart(0)
                  .columnEnd(1)
                }
                LazyForEach(this.dataSource, (forum: SelfFollowForum) => {
                  GridItem() {
                    ForumItem({
                      forum: forum,
                      themeState: this.themeState,
                      imageLoadType: this.imageLoadTypeState.value,
                      isWifi: this.isWifiState.value,
                      signingForumName: this.signingForumName,
                      isSigningAll: this.isSigningAllForums,
                      listMode: HOME_LIST_MODE_DOUBLE_COMPACT,
                      onSignClick: (f: SelfFollowForum) => {
                        this.handleSignForum(f).catch((err: Error) => {
                          Logger.error(TAG, `[HomePage] handleSignForum failed: ${err.message}`);
                        });
                      },
                      onItemClick: (fname: string) => this.navigateToForum(fname)
                    })
                  }
                }, (forum: SelfFollowForum) => `${forum.fid}`)

                if (this.isLoading && this.forumCount > 0) {
                  GridItem() {
                    LoadingView({ message: getResourceString($r('app.string.loading_more')) })
                      .height(60)
                      .width('100%')
                  }
                }
              }
              .columnsTemplate('1fr 1fr')
              .columnsGap(10)
              .rowsGap(10)
              // bottom 避让悬浮 TabBar（64 + 20 = 84vp）
              .padding({ top: 8, left: 16, right: 16, bottom: 84 })
              .scrollBar(BarState.Off)
              .edgeEffect(EdgeEffect.Spring)
              .cachedCount(4, true)
              .clip(false)
              .backgroundColor($r('app.color.page_background'))
              .onReachEnd(() => this.onReachEnd())
            } else {
              // #234 单列模式：List + 横向布局（头像在左 + 文字在中 + 签在右）
              List({ space: 10, scroller: this.scroller }) {
                if (this.recentForumsState.value && this.recentForums.length > 0) {
                  ListItem() {
                    this.RecentForumsBuilder()
                  }
                }
                LazyForEach(this.dataSource, (forum: SelfFollowForum) => {
                  ListItem() {
                    // #138 改用独立子组件 + @Param，签到状态变化时精准触发 UI 更新
                    ForumItem({
                      forum: forum,
                      themeState: this.themeState,
                      imageLoadType: this.imageLoadTypeState.value,
                      isWifi: this.isWifiState.value,
                      signingForumName: this.signingForumName,
                      isSigningAll: this.isSigningAllForums,
                      listMode: HOME_LIST_MODE_SINGLE,
                      onSignClick: (f: SelfFollowForum) => {
                        this.handleSignForum(f).catch((err: Error) => {
                          Logger.error(TAG, `[HomePage] handleSignForum failed: ${err.message}`);
                        });
                      },
                      onItemClick: (fname: string) => this.navigateToForum(fname)
                    })
                  }
                }, (forum: SelfFollowForum) => `${forum.fid}`)

                if (this.isLoading && this.forumCount > 0) {
                  ListItem() {
                    LoadingView({ message: getResourceString($r('app.string.loading_more')) })
                      .height(60)
                  }
                }
              }
              .height('100%')
              // #194 混合式：padding top 改为小值（避让已由外层 Column padding top 处理）
              // bottom 避让悬浮 TabBar（barHeight 64 + barBottomMargin 20 = 84vp），确保最后一项可点击
              .padding({ top: 8, left: 16, right: 16, bottom: 84 })
              .scrollBar(BarState.Off)
              .edgeEffect(EdgeEffect.Spring)
              .cachedCount(10, true)
              // #194 clip(false) 让内容穿透到 titleBar 下方，titleBar 对穿透内容做模糊
              .clip(false)
              // #194 backgroundColor 让穿透区域有内容背景色，避免 titleBar 下方显示灰色遮罩
              .backgroundColor($r('app.color.page_background'))
              .onReachEnd(() => this.onReachEnd())
            }
          }
          .layoutWeight(1)
          // #194 混合式：Refresh clip(false) 让 List/Grid 穿透内容不被裁剪
          .clip(false)
          .backgroundColor($r('app.color.page_background'))
          .onRefreshing(() => this.onRefresh())
        }
      }
      .width('100%')
      .height('100%')
      // #194 混合式：外层 Column padding top 避让状态栏 + titleBar
      .padding({ top: this.statusBarHeight + TITLE_BAR_HEIGHT })
      .backgroundColor($r('app.color.page_background'))
    }
    .titleBar({
      // #194 不设 enableComponentSafeArea，让内容穿透到 titleBar 下方（配合 clip(false) + cachedCount）
      // titleBar 的 GRADIENT_BLUR + ADAPTIVE 对穿透内容做模糊，避免不透明背景板遮挡
      content: {
        title: {
          mainTitle: $r('app.string.tab_home')
        },
        menu: {
          maxCount: 4,
          value: [{
            content: {
              icon: $r('app.media.ic_search'),
              isEnabled: true,
              action: () => this.navigateToSearch()
            }
          }, {
            content: {
              icon: $r('app.media.ic_sort'),
              isEnabled: this.loginState.value && this.forumCount > 0,
              action: () => this.toggleForumSort()
            }
          }, {
    content: {
      icon: $r('app.media.ic_oksign'),
      isEnabled: !this.isSigningAllForums && this.loginState.value,
      action: () => {
        this.signAllForums().catch((err: Error) => {
          Logger.error(TAG, `[HomePage] signAllForums failed: ${err.message}`);
        });
      }
    }
  }, {
            content: {
              icon: $r('app.media.ic_settings'),
              isEnabled: true,
              action: () => this.navigateToSettings()
            }
          }]
        }
      },
      style: {
        // GRADIENT_BLUR 渐变模糊：标题栏顶部模糊→底部清晰，无硬边
        scrollEffectOpts: {
          enableScrollEffect: true,
          scrollEffectType: ScrollEffectType.GRADIENT_BLUR
        },
        // IMMERSIVE 沉浸光感材质：真正沉浸光感，强度跟随用户设置（SettingsPage）
        systemMaterialEffect: {
          materialType: MATERIAL_TYPE_IMMERSIVE,
          materialLevel: resolveMaterialLevel(this.materialLevelState.value)
        },
        // #194 originalStyle：滚动效果生效前的初始样式，图标颜色跟随主题色（标题用默认色）
        originalStyle: {
          contentStyle: {
            menuStyle: { iconColor: this.themeState.primary }
          }
        },
        // #194 scrollEffectStyle：滚动效果生效后的样式，图标颜色跟随主题色（标题用默认色）
        scrollEffectStyle: {
          contentStyle: {
            menuStyle: { iconColor: this.themeState.primary }
          }
        }
      },
      // 避让状态栏：setWindowLayoutFullScreen(true) 全屏模式下 titleBar 默认不避让状态栏
      avoidLayoutSafeArea: true
    })
    .bindToScrollable([this.scroller])
    // #194 HomePage 是 Tab 子页面，不需要返回按钮
    .hideBackButton(true)
    .backgroundColor($r('app.color.page_background'))
  }

  /**
   * 长按删除最近浏览贴吧记录
   */
  private deleteRecentForum(forumName: string): void {
    this.getUIContext().getPromptAction().showDialog({
      title: getResourceString($r('app.string.delete_confirm_title')),
      buttons: [
        {
          text: getResourceString($r('app.string.cancel')),
          color: $r('app.color.text_secondary')
        },
        {
          text: getResourceString($r('app.string.delete')),
          color: $r('app.color.primary')
        }
      ]
    }).then((result: DeleteDialogResult) => {
      if (result.index === 1) {
        RecentForumHistory.remove(forumName).then(() => {
          this.allRecentForums = this.allRecentForums.filter((item: RecentForumItem) => item.name !== forumName);
          this.updateDisplayRecentForums();
        }).catch((err: Error) => {
          Logger.error(TAG, `[HomePage] delete recent forum failed: ${err.message}`);
        });
      }
    }).catch((err: Error) => {
      Logger.error(TAG, `[HomePage] deleteRecentForum dialog failed: ${err.message}`);
    });
  }

  @Builder
  RecentForumsBuilder() {
    Column() {
      Row() {
        Text($r('app.string.recent_forums_title'))
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_secondary'))
        Blank()
        Row({ space: 4 }) {
          Text(this.isRecentForumsExpanded ? $r('app.string.collapse') : $r('app.string.expand'))
            .fontSize(13)
            .fontColor(this.themeState.primary)
          Image($r('app.media.ic_chevron_right'))
            .width(12)
            .height(12)
            .fillColor(this.themeState.primary)
            .rotate({ angle: this.isRecentForumsExpanded ? 270 : 90 })
            .animation({ duration: 200 })
        }
        .padding({ left: 8, right: 4, top: 2, bottom: 2 })
        .onClick(() => {
          this.toggleRecentForumsExpand();
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ bottom: 10 })
      .padding({ left: 4, right: 4 })

      if (this.isRecentForumsExpanded) {
        Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
          ForEach(this.recentForums, (item: RecentForumItem) => {
            Row({ space: 6 }) {
              if (item.avatar.length > 0) {
                Image(item.avatar)
                  .width(22)
                  .height(22)
                  .borderRadius(11)
                  .objectFit(ImageFit.Cover)
                  .alt($r('app.media.startIcon'))
                  .onError(() => { })
              } else {
                Text(item.name.substring(0, 1).toUpperCase())
                  .width(22)
                  .height(22)
                  .fontSize(11)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(Color.White)
                  .textAlign(TextAlign.Center)
                  .backgroundColor(this.themeState.primary)
                  .borderRadius(11)
              }
              Text(item.name)
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text_secondary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .height(36)
            .padding({ left: 10, right: 10 })
            .borderRadius(18)
            .backgroundColor($r('app.color.input_background'))
            .margin({ right: 8, bottom: 8 })
            .onClick(() => this.navigateToForum(item.name))
            .gesture(
              LongPressGesture({ repeat: false, duration: 500 })
                .onAction(() => {
                  this.deleteRecentForum(item.name);
                })
            )
          }, (item: RecentForumItem) => item.name)
        }
        .width('100%')
        .padding({ left: 4, right: 4 })
      } else {
        Scroll() {
          Row({ space: 8 }) {
            ForEach(this.recentForums, (item: RecentForumItem) => {
              Row({ space: 6 }) {
                if (item.avatar.length > 0) {
                  Image(item.avatar)
                    .width(24)
                    .height(24)
                    .borderRadius(12)
                    .objectFit(ImageFit.Cover)
                    .alt($r('app.media.startIcon'))
                    .onError(() => { })
                } else {
                  Text(item.name.substring(0, 1).toUpperCase())
                    .width(24)
                    .height(24)
                    .fontSize(12)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(Color.White)
                    .textAlign(TextAlign.Center)
                    .backgroundColor(this.themeState.primary)
                    .borderRadius(12)
                }
                Text(item.name)
                  .fontSize(14)
                  .fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.text_secondary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .height(44)
              .padding({ left: 12, right: 12 })
              .borderRadius(18)
              .backgroundColor($r('app.color.input_background'))
              .onClick(() => this.navigateToForum(item.name))
              .gesture(
                LongPressGesture({ repeat: false, duration: 500 })
                  .onAction(() => {
                    this.deleteRecentForum(item.name);
                  })
              )
            }, (item: RecentForumItem) => item.name)
          }
          .height(44)
          .padding({ left: 4, right: 4 })
        }
        .width('100%')
        .height(44)
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .padding({ top: 12, bottom: this.isRecentForumsExpanded ? 4 : 12, left: 12, right: 12 })
    .backgroundColor($r('app.color.card_background'))
    .borderRadius(RADIUS_CARD)
    .border({ width: BORDER_HAIRLINE, color: $r('app.color.divider') })
    .margin({ bottom: 4 })
  }

  // #138 ForumItemBuilder 已抽为独立 @ComponentV2 ForumItem（文件末尾定义）
  // @ObservedV2 SelfFollowForum + @Param forum 字段变化时精准触发 UI 更新
  // 解决下拉刷新签到状态不更新问题
}

/**
 * #138 关注吧列表项独立子组件
 * @Param forum：@ObservedV2 SelfFollowForum 字段变化时精准触发 UI 更新
 * 解决 LazyForEach keyGenerator 用 fid 导致相同 fid item 复用旧实例、isSigned 变化不刷新的问题
 * A11 GlobalReuse：加 @ReusableV2，吧列表滚动时复用减少创建/销毁开销（无 @Local 字段，无需 aboutToReuse）
 */
@ReusableV2
@ComponentV2
struct ForumItem {
  @Require @Param forum: SelfFollowForum;
  @Require @Param themeState: ThemeState;
  // 图片加载策略（#81）通过 @Param 从父组件传入，避免子组件直接访问 AppStorageV2
  @Param imageLoadType: number = 0;
  @Param isWifi: boolean = false;
  // 签到中的吧 fname（用于按钮 loading 态防抖）
  @Param signingForumName: string = '';
  // 是否正在执行一键签到（未签卡片呈现简洁「签到中」反馈）
  @Param isSigningAll: boolean = false;
  // #234 列表模式：0=单列横向布局 / 1=双列完整纵向布局 / 2=双列精简纵向布局
  @Param listMode: number = 0;
  // 签到回调（父组件处理 API 调用 + 状态更新）
  @Event onSignClick: (forum: SelfFollowForum) => void = () => {};
  // 点击跳转吧页回调
  @Event onItemClick: (fname: string) => void = () => {};

  build() {
    if (this.listMode === HOME_LIST_MODE_DOUBLE_FULL) {
      // #234 双列完整模式：纵向布局（头像在上 + 吧名/meta 在中 + 签在底）+ 独立圆角卡片
      Column() {
        // 头像（居中，72px）
        if (this.forum.avatar.length > 0 && shouldLoad(this.imageLoadType, this.isWifi)) {
          Image(this.forum.avatar)
            .width(72)
            .height(72)
            .borderRadius(36)
            .objectFit(ImageFit.Cover)
            .backgroundColor($r('app.color.input_background'))
            .alt($r('app.media.startIcon'))
            .syncLoad(true)
            .interpolation(ImageInterpolation.Low)
            .onError(() => { })
            .hitTestBehavior(HitTestMode.Transparent)
        } else {
          Column() {
            Text(this.forum.fname.length > 0 ? this.forum.fname.charAt(0).toUpperCase() : '?')
              .fontSize(28)
              .fontWeight(FontWeight.Bold)
              .fontColor(Color.White)
          }
          .width(72)
          .height(72)
          .borderRadius(36)
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
          .linearGradient({
            angle: 135,
            colors: [[this.themeState.primary, 0.0], [$r('app.color.accent_blue'), 1.0]]
          })
        }

        // 吧名
        Text(this.forum.fname)
          .fontSize(15)
          .fontWeight(600)
          .fontColor($r('app.color.text_primary'))
          .textAlign(TextAlign.Center)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 10 })

        // Lv 标签
        Text(`Lv.${this.forum.level}`)
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.themeState.accentText)
          .backgroundColor(this.themeState.badgeBg)
          .padding({ left: 7, right: 7, top: 1, bottom: 1 })
          .borderRadius(RADIUS_PILL)
          .maxLines(1)
          .margin({ top: 6 })

        // 签到按钮 / 已签到 pill
        if (this.forum.isSigned) {
          Text($r('app.string.forum_signed'))
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.success'))
            .backgroundColor($r('app.color.success_light'))
            .borderRadius(RADIUS_PILL)
            .padding({ left: 10, right: 10, top: 4, bottom: 4 })
            .maxLines(1)
            .margin({ top: 8 })
            .hitTestBehavior(HitTestMode.Transparent)
        } else {
          Text((this.isSigningAll || this.signingForumName === this.forum.fname)
            ? $r('app.string.forum_signing_short')
            : $r('app.string.forum_sign'))
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.themeState.accentText)
            .backgroundColor(this.themeState.badgeBg)
            .borderRadius(RADIUS_PILL)
            .padding({ left: 10, right: 10, top: 4, bottom: 4 })
            .maxLines(1)
            .margin({ top: 8 })
            .hitTestBehavior(HitTestMode.Block)
            .onClick(() => {
              this.onSignClick(this.forum);
            })
        }
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 16, bottom: 16 })
      .alignItems(HorizontalAlign.Center)
      .backgroundColor($r('app.color.card_background'))
      .borderRadius(RADIUS_CARD)
      .border({ width: BORDER_HAIRLINE, color: $r('app.color.divider') })
      .onClick(() => this.onItemClick(this.forum.fname))
    } else if (this.listMode === HOME_LIST_MODE_DOUBLE_COMPACT) {
      // #234 双列精简模式：纵向紧凑布局（Lv 标签 + 已签角标在上，吧名在下）+ 独立圆角卡片
      Column() {
        Row() {
          // Lv 标签（顶部，左对齐）
          Text(`Lv.${this.forum.level}`)
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.themeState.accentText)
            .backgroundColor(this.themeState.badgeBg)
            .padding({ left: 7, right: 7, top: 1, bottom: 1 })
            .borderRadius(RADIUS_PILL)
            .maxLines(1)
            .flexShrink(0)

          Blank()

          if (this.forum.isSigned) {
            SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
              .fontSize(14)
              .fontColor([$r('app.color.success')])
          } else if (this.isSigningAll || this.signingForumName === this.forum.fname) {
            LoadingProgress()
              .width(13)
              .height(13)
              .color(this.themeState.accentText)
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        // 吧名（底部，左对齐，单行省略）
        Text(this.forum.fname)
          .fontSize(15)
          .fontWeight(600)
          .fontColor($r('app.color.text_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 6 })
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 11, bottom: 11 })
      .alignItems(HorizontalAlign.Start)
      .backgroundColor($r('app.color.card_background'))
      .borderRadius(RADIUS_CARD)
      .border({ width: BORDER_HAIRLINE, color: $r('app.color.divider') })
      .onClick(() => this.onItemClick(this.forum.fname))
    } else {
      // #234 单列模式：横向布局（头像在左 + 文字在中 + 签在右）
      Row() {
        // #81 shouldLoad=false（如智能无图+移动网络）时走首字母 fallback，省流且 UX 一致
        if (this.forum.avatar.length > 0 && shouldLoad(this.imageLoadType, this.isWifi)) {
          Image(this.forum.avatar)
            .width(48)
            .height(48)
            .borderRadius(24)
            .objectFit(ImageFit.Cover)
            .backgroundColor($r('app.color.input_background'))
            .alt($r('app.media.startIcon'))
            // A5 图片优化：吧头像，同步加载避免闪烁 + 低质量插值 + 错误兜底
            .syncLoad(true)
            .interpolation(ImageInterpolation.Low)
            .onError(() => { /* 吧头像加载失败静默处理 */ })
            // #92 HitTestMode.Transparent：让触控穿透到父 List，避免 fling 期间碰到图片导致触控丢失
            .hitTestBehavior(HitTestMode.Transparent)
        } else {
          Column() {
            Text(this.forum.fname.length > 0 ? this.forum.fname.charAt(0).toUpperCase() : '?')
              .fontSize(20)
              .fontWeight(FontWeight.Bold)
              .fontColor(Color.White)
          }
          .width(48)
          .height(48)
          .borderRadius(24)
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
          .linearGradient({
            angle: 135,
            colors: [[this.themeState.primary, 0.0], [$r('app.color.accent_blue'), 1.0]]
          })
        }

        Column() {
          // 吧名独占一行：吧名长时不被 Lv 标签挤压，省略号显示更自然
          Text(this.forum.fname)
            .fontSize(16)
            .fontWeight(600)
            .fontColor($r('app.color.text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })

          // meta 行：Lv 标签 + 关注数 · 帖子数
          // Lv 标签从吧名行移到此处，避免吧名长时与签到按钮视觉拥挤
          Row() {
            Text(`Lv.${this.forum.level}`)
              .fontSize(11)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.themeState.accentText)
              .backgroundColor(this.themeState.badgeBg)
              .padding({ left: 7, right: 7, top: 1, bottom: 1 })
              .borderRadius(RADIUS_PILL)
              .maxLines(1)
              .flexShrink(0)
              .margin({ right: 6 })

            Text($r('app.string.forum_meta_format', formatCount(this.forum.memberCount), formatCount(this.forum.threadNum)))
              .fontSize(13)
              .fontColor($r('app.color.text_secondary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
          }
          .alignItems(VerticalAlign.Center)
          .margin({ top: 4 })
        }
        .alignItems(HorizontalAlign.Start)
        .margin({ left: 12, right: 8 })
        .layoutWeight(1)

        // 右侧：签到按钮（未签到）/ 已签到 pill（已签到），issue 功能4
        // #138 @Param forum.isSigned 变化时自动触发本 if 分支重新求值
        if (this.forum.isSigned) {
          // 已签到 pill：不可点击，仅展示
          Text($r('app.string.forum_signed'))
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.success'))
            .backgroundColor($r('app.color.success_light'))
            .borderRadius(RADIUS_PILL)
            .padding({ left: 10, right: 10, top: 4, bottom: 4 })
            .maxLines(1)
            .flexShrink(0)
            // 已签到状态下允许触控穿透到父 ListItem，保留点击跳转吧页能力
            .hitTestBehavior(HitTestMode.Transparent)
        } else {
          // 签到按钮：可点击，调用 signForum
          Text((this.isSigningAll || this.signingForumName === this.forum.fname)
            ? $r('app.string.forum_signing_short')
            : $r('app.string.forum_sign'))
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.themeState.accentText)
            .backgroundColor(this.themeState.badgeBg)
            .borderRadius(RADIUS_PILL)
            .padding({ left: 10, right: 10, top: 4, bottom: 4 })
            .maxLines(1)
            .flexShrink(0)
            // Block：阻止触控穿透到父 ListItem，避免签到时同时触发跳转
            .hitTestBehavior(HitTestMode.Block)
            .onClick(() => {
              this.onSignClick(this.forum);
            })
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 12 })
      .alignItems(VerticalAlign.Center)
      // 卡片化单列列表：独立圆角卡片 + 柔和阴影（替代 0.5px 分割线列表的过时观感）
      .backgroundColor($r('app.color.card_background'))
      .borderRadius(RADIUS_CARD)
      .border({ width: BORDER_HAIRLINE, color: $r('app.color.divider') })
      .onClick(() => this.onItemClick(this.forum.fname))
    }
  }
}
