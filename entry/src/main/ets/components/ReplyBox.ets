import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { common } from '@kit.AbilityKit';
import { inputMethod } from '@kit.IMEKit';
import { window } from '@kit.ArkUI';
import { TiebaAPI } from '../api/TiebaAPI';
import { getResourceString } from '../utils/ResourceUtil';
import { EmoticonManager, EmoticonInfo } from '../utils/EmoticonManager';
import { AppStorageManager } from '../data/AppStorage';
import { StringPrefs } from '../data/PreferenceKeys';
import { UploadedPicInfo } from '../utils/ImageUploader';
import { connectTheme, ThemeState } from '../theme/ThemeManager';
import { RADIUS_SM, RADIUS_PILL, BORDER_HAIRLINE } from '../theme/DesignTokens';
import { SafeBottomState, connectSafeBottom } from '../model/AppStorageV2Models';
import { VibratorUtil } from '../utils/VibratorUtil';
import { PostInfo } from '../model/ForumModels';
import { formatRelativeTime } from '../utils/TimeUtil';
import { RichContentText } from './RichContentText';
import { resolveAuthorDisplayName, normalizeFloorNumber } from '../utils/CommentRenderUtil';
import { loadReplyDraft, saveReplyDraft, clearReplyDraft } from '../utils/DraftManager';
import { Logger } from '../utils/Logger';

const TAG: string = 'ReplyBox';

/**
 * 内嵌回复框组件（替代原 ReplyPage 跳转方案）
 *
 * 通过 bindSheet 半模态弹出，由父组件（ThreadPage / SubPostsPage）触发显示。
 * 接收回复目标参数（tid/fid/forumName + 可选楼中楼参数），
 * 内部管理 content/selectedImages/showEmojiPanel 等本地状态。
 *
 * 实现：
 *   - 文本回复 + 表情面板（#(表情名) 插入）
 *   - 图片上传（选择图片 → 上传至 /c/s/uploadPicture → #(pic,picId,w,h) 嵌入 content）
 *   - 楼中楼回复时 content 自动加前缀 "回复 #(reply, portrait, userName) :"（对齐 ReplyPage.kt:658）
 *   - 调用 TiebaAPI.addPost 发送，成功后通过 onSentSuccess 回调通知父组件
 *   - 表情面板与键盘互斥：点表情按钮主动 clearFocus 收键盘
 *
 * 使用方式（父组件）：
 *   @Local showReplySheet: boolean = false;
 *   @Local replyTarget: ReplyTarget = new ReplyTarget();
 *   @Builder ReplySheetBuilder() {
 *     ReplyBox({
 *       tid: this.replyTarget.tid,
 *       fid: this.replyTarget.fid,
 *       forumName: this.replyTarget.forumName,
 *       postId: this.replyTarget.postId,
 *       subPostId: this.replyTarget.subPostId,
 *       replyUid: this.replyTarget.replyUid,
 *       replyUserName: this.replyTarget.replyUserName,
 *       replyUserPortrait: this.replyTarget.replyUserPortrait,
 *       floor: this.replyTarget.floor,
 *       onSentSuccess: () => { this.showReplySheet = false; },
 *       onClose: () => { this.showReplySheet = false; }
 *     })
 *   }
 *   // 触发：this.replyTarget = ...; this.showReplySheet = true;
 *   // bindSheet($$this.showReplySheet, this.ReplySheetBuilder(), { ... })
 */

/** 回帖内容最大长度（对齐 Android ReplyPage EditText maxLength） */
const MAX_CONTENT_LENGTH: number = 2000;
/** 单次回帖最多图片数（对齐 Android ReplyPage 限制） */
const MAX_IMAGE_COUNT: number = 9;
/** 文本编辑区默认高度（一般高度约 4~5 行，支持拖拽顶柄或点击展开按钮手动调高） */
const DEFAULT_EDITOR_HEIGHT_VP: number = 120;
/** 文本编辑区最小/最大高度（vp） */
const MIN_EDITOR_HEIGHT_VP: number = 96;
const MAX_EDITOR_HEIGHT_VP: number = 440;
/** 默认窗口高度兜底（vp），registerKeyboardListener 获取真实窗口高度后覆盖 */
const DEFAULT_WINDOW_HEIGHT_VP: number = 820;

/**
 * 回复目标参数（父组件统一持有，每次打开 sheet 时新建实例触发 @Local 刷新）
 * 字段含义对齐 ReplyPage 路由参数
 *
 * #243 新增 originalPost 字段：承载楼中楼回复时的原帖完整信息（头像/楼层/用户名/时间/正文 fragments）
 * 用于 OriginalPostPreview 预览卡片渲染。普通回帖时保持默认空对象（pid=0），ReplyBox 内通过
 * originalPost.pid > 0 判断是否显示预览卡片
 *
 * 类型选择 PostInfo（#243 用户决策"复用 PostInfo"）：
 * - ThreadPage 楼中楼场景：直接传入楼层 PostInfo
 * - SubPostsPage 楼中楼场景：把 SubPostInfo 转换为 PostInfo（spid→pid、author/fragments/floor/createTime 复制）
 */
export class ReplyTarget {
  tid: number = 0;
  fid: number = 0;
  forumName: string = '';
  postId: number = 0;
  subPostId: number = 0;
  replyUid: number = 0;
  replyUserName: string = '';
  replyUserPortrait: string = '';
  floor: number = 0;
  /** #243 原帖预览数据（仅楼中楼场景 pid > 0 时显示预览卡片） */
  originalPost: PostInfo = new PostInfo();
}

@ComponentV2
export struct ReplyBox {
  /** 主题帖 id */
  @Param tid: number = 0;
  /** 贴吧 id */
  @Param fid: number = 0;
  /** 贴吧名 */
  @Param forumName: string = '';
  /** 楼中楼回复参数（postId > 0 即楼中楼场景） */
  @Param postId: number = 0;
  @Param subPostId: number = 0;
  @Param replyUid: number = 0;
  @Param replyUserName: string = '';
  @Param replyUserPortrait: string = '';
  /** 楼层号（仅用于标题显示，目前不在 ReplyBox 内使用） */
  @Param floor: number = 0;
  /**
   * #243 原帖预览数据（仅楼中楼场景 pid > 0 时显示预览卡片）
   * 父组件 openReplyBox 楼中楼场景传入完整 PostInfo，普通回帖保持默认空对象
   */
  @Param originalPost: PostInfo = new PostInfo();

  /** 发送成功回调（父组件用于关闭 sheet 并刷新列表） */
  @Event onSentSuccess?: () => void;
  /** 关闭回调（用户点击关闭/蒙层关闭时触发） */
  @Event onClose?: () => void;

  /** 输入框内容（不含楼中楼前缀，发送时拼前缀） */
  @Local content: string = '';
  /** 是否正在发送 */
  @Local isSending: boolean = false;
  /** 是否显示表情面板 */
  @Local showEmojiPanel: boolean = false;
  /** #243 原帖预览卡片展开/收起状态（默认收起显示 2 行预览） */
  @Local isOriginalPostExpanded: boolean = false;
  /** 当前用户显示名（从 AppStorageManager 读取，用作 name_show） */
  @Local nameShow: string = '';
  /** 表情列表（一次性加载缓存） */
  @Local emoticons: EmoticonInfo[] = [];
  /** 已选图片 uri 数组（photoAccessHelper 返回的 uri） */
  @Local selectedImages: string[] = [];
  /** 图片上传中（含压缩+分块上传全流程） */
  @Local isUploading: boolean = false;
  /** 原图模式开关（true=10MB 阈值不压缩，false=5MB 阈值压缩） */
  @Local isOriginImage: boolean = false;
  /** 键盘高度（vp）：手动键盘避让用，见 registerKeyboardListener */
  @Local keyboardHeightVp: number = 0;
  /** 文本编辑区高度（vp）：默认一般高度 120vp，可拖拽顶柄或点展开按钮手动调高 */
  @Local editorHeightVp: number = DEFAULT_EDITOR_HEIGHT_VP;
  /** 当前窗口总高度（vp）：用于计算展开态编辑区安全上限，防止顶出屏幕或被键盘遮挡 */
  @Local windowHeightVp: number = DEFAULT_WINDOW_HEIGHT_VP;
  @Local safeBottomState: SafeBottomState = connectSafeBottom();
  @Local themeState: ThemeState = connectTheme();

  /** keyboardHeightChange 监听持有的窗口引用（aboutToDisappear 注销用） */
  private keyboardWindow: window.Window | null = null;
  /** 拖拽调节高度起始基准值（vp） */
  private dragStartHeightVp: number = DEFAULT_EDITOR_HEIGHT_VP;
  /** 组件销毁标志：异步回调内守卫，避免销毁后写 @Local */
  private isDestroyed: boolean = false;
  /** 是否已成功发送（决定销毁时是否保留未发草稿） */
  private didSendSuccess: boolean = false;

  // Toast 提示 helper（API 12+ 推荐用 UIContext.getPromptAction() 替代全局 promptAction）
  private showToast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message });
    } catch (err) {
      Logger.warn(TAG, `[ReplyBox] showToast failed: ${(err as Error).message}`);
    }
  }

  async aboutToAppear(): Promise<void> {
    this.emoticons = EmoticonManager.getAllEmoticons();
    this.registerKeyboardListener();
    // 恢复同回复目标下尚未发送的草稿（防止误关闭半模态导致长回复丢失）
    const savedDraft: string = loadReplyDraft(this.tid, this.postId, this.subPostId);
    if (savedDraft.length > 0 && this.content.length === 0) {
      this.content = savedDraft;
      this.showToast(getResourceString($r('app.string.reply_draft_restored')));
    }
    // 读取当前用户显示名（对齐 TiebaLite AccountUtil.nameShow，HarmonyOS 用 AppStorage 存储）
    try {
      const nickname: string = await AppStorageManager.getInstance().getString(StringPrefs.NICKNAME.key);
      if (this.isDestroyed) {
        return;
      }
      this.nameShow = nickname;
    } catch (err) {
      Logger.warn(TAG, `[ReplyBox] read nickname failed: ${(err as Error).message}`);
    }
    if (!this.isDestroyed && this.nameShow.length === 0) {
      this.nameShow = getResourceString($r('app.string.profile_default_name'));
      Logger.warn(TAG, '[ReplyBox] nameShow is empty, fallback to default');
    }
  }

  /** 是否为楼中楼回复（postId > 0 即为楼中楼场景） */
  isSubPostReply(): boolean {
    return this.postId > 0;
  }

  /**
   * 注册键盘高度监听（手动键盘避让）
   * 沉浸式全屏窗口（setWindowLayoutFullScreen）下 bindSheet 内置键盘避让
   * （TRANSLATE_AND_RESIZE / RESIZE_ONLY）实测均不压缩 LARGE 面板，工具栏被键盘遮挡；
   * 改为监听 keyboardHeightChange，对根容器加等高底部 padding（sheet 侧 keyboardAvoidMode 置 NONE）
   */
  private registerKeyboardListener(): void {
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      window.getLastWindow(ctx).then((win: window.Window) => {
        if (this.isDestroyed) {
          return;
        }
        this.keyboardWindow = win;
        try {
          const rectHeightPx: number = win.getWindowProperties().windowRect.height;
          if (rectHeightPx > 0) {
            this.windowHeightVp = this.getUIContext().px2vp(rectHeightPx);
          }
        } catch (rectErr) {
          Logger.warn(TAG, `[ReplyBox] getWindowProperties failed: ${(rectErr as Error).message}`);
        }
        win.on('keyboardHeightChange', (heightPx: number) => {
          if (this.isDestroyed) {
            return;
          }
          this.keyboardHeightVp = this.getUIContext().px2vp(heightPx);
        });
      }).catch((err: Error) => {
        Logger.warn(TAG, `[ReplyBox] getLastWindow failed: ${err.message}`);
      });
    } catch (err) {
      Logger.warn(TAG, `[ReplyBox] register keyboard listener failed: ${(err as Error).message}`);
    }
  }

  aboutToDisappear(): void {
    this.isDestroyed = true;
    // 未发送成功时自动保存草稿，关闭回看原帖再回来可无缝续写
    if (!this.didSendSuccess) {
      saveReplyDraft(this.tid, this.postId, this.subPostId, this.content);
    }
    if (this.keyboardWindow !== null) {
      try {
        this.keyboardWindow.off('keyboardHeightChange');
      } catch (err) {
        Logger.warn(TAG, `[ReplyBox] off keyboardHeightChange failed: ${(err as Error).message}`);
      }
      this.keyboardWindow = null;
    }
  }

  /** 被回复用户的可读显示名（优先 nickname，兼容纯 replyUserName） */
  private getReplyTargetDisplayName(): string {
    if (this.originalPost.pid > 0) {
      return resolveAuthorDisplayName(this.originalPost.author, this.replyUserName);
    }
    return this.replyUserName;
  }

  /** placeholder 提示文案 */
  buildPlaceholder(): string {
    const targetName: string = this.getReplyTargetDisplayName();
    if (this.isSubPostReply() && targetName.length > 0) {
      return getResourceString($r('app.string.reply_subpost_placeholder', targetName));
    }
    return getResourceString($r('app.string.reply_thread_placeholder'));
  }

  /** 一键清空当前输入与对应草稿 */
  private clearDraftAndContent(): void {
    this.content = '';
    clearReplyDraft(this.tid, this.postId, this.subPostId);
  }

  /** 字数计数器颜色（接近上限预警、达上限高亮警示） */
  private getCounterColor(): ResourceColor {
    if (this.content.length >= MAX_CONTENT_LENGTH) {
      return $r('app.color.error');
    }
    if (this.content.length >= Math.floor(MAX_CONTENT_LENGTH * 0.9)) {
      return $r('app.color.warning');
    }
    return $r('app.color.text_caption');
  }

  /** 计算当前视口与键盘/面板组合下，编辑区可安全展开的最大高度（vp） */
  private getMaxEditorHeightVp(): number {
    const bottomInset: number = this.keyboardHeightVp > 0 ? this.keyboardHeightVp : this.safeBottomState.value;
    const overhead: number = 18 /* dragHandle */ + 48 /* topBar */ + 48 /* toolbar */
      + (this.originalPost.pid > 0 ? (this.isOriginalPostExpanded ? 156 : 96) : 0)
      + (this.selectedImages.length > 0 ? 84 : 0)
      + (this.showEmojiPanel ? 280 : 0)
      + bottomInset
      + 76 /* 状态栏 + 半模态顶部留白 */;
    const available: number = this.windowHeightVp - overhead;
    return Math.max(MIN_EDITOR_HEIGHT_VP, Math.min(MAX_EDITOR_HEIGHT_VP, Math.floor(available)));
  }

  /** 当前生效的编辑区高度（自动限制在安全范围内，确保工具栏始终贴于键盘上方） */
  private getEffectiveEditorHeightVp(): number {
    const maxH: number = this.getMaxEditorHeightVp();
    return Math.max(MIN_EDITOR_HEIGHT_VP, Math.min(this.editorHeightVp, maxH));
  }

  /** 当前编辑区是否处于手动展开态 */
  private isEditorExpanded(): boolean {
    return this.getEffectiveEditorHeightVp() >= DEFAULT_EDITOR_HEIGHT_VP + 60;
  }

  /** 在默认一般高度与展开大高度之间平滑切换 */
  private toggleEditorHeight(): void {
    VibratorUtil.light();
    const targetHeight: number = this.isEditorExpanded()
      ? DEFAULT_EDITOR_HEIGHT_VP
      : Math.max(DEFAULT_EDITOR_HEIGHT_VP + 120, this.getMaxEditorHeightVp());
    this.getUIContext()?.animateTo({
      duration: 200,
      curve: Curve.EaseInOut
    }, () => {
      this.editorHeightVp = targetHeight;
    });
  }

  /** 顶部手势拖拽调高柄（向上拖拉高、向下拖恢复默认高度，轻点也可一键切换） */
  @Builder
  DragResizeHandle() {
    Row() {
      Row()
        .width(36)
        .height(4)
        .borderRadius(RADIUS_PILL)
        .backgroundColor($r('app.color.comment_accent_bar'))
    }
    .width('100%')
    .height(18)
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
    .backgroundColor($r('app.color.card_background'))
    .hitTestBehavior(HitTestMode.Block)
    .onClick(() => {
      this.toggleEditorHeight();
    })
    .gesture(
      PanGesture({ direction: PanDirection.Vertical, distance: 4 })
        .onActionStart(() => {
          this.dragStartHeightVp = this.getEffectiveEditorHeightVp();
        })
        .onActionUpdate((event: GestureEvent) => {
          const maxH: number = this.getMaxEditorHeightVp();
          const nextHeight: number = this.dragStartHeightVp - event.offsetY;
          this.editorHeightVp = Math.max(MIN_EDITOR_HEIGHT_VP, Math.min(maxH, Math.round(nextHeight)));
        })
    )
  }

  /**
   * 构造发送给后端的最终 content
   * 楼中楼回复时自动加前缀 "回复 #(reply, portrait, userName) :"（对齐 ReplyPage.kt:658）
   */
  buildFinalContent(): string {
    if (this.isSubPostReply() && this.replyUserName.length > 0) {
      return `回复 #(reply, ${this.replyUserPortrait}, ${this.replyUserName}) :${this.content}`;
    }
    return this.content;
  }

  /** 表情点击：将 #(表情名) 追加到 content 末尾 */
  onEmoticonClick(emoticon: EmoticonInfo): void {
    const mark: string = EmoticonManager.buildEmoticonMark(emoticon.name);
    this.content = this.content + mark;
  }

  /**
   * 切换表情面板显隐
   * 互斥逻辑（#88 键盘避让）：
   *   - 打开表情面板：主动 clearFocus 收起键盘
   *   - 关闭表情面板：主动 requestFocus('replyTextArea') 让 TextArea 获焦，触发键盘自动弹出
   *     之前关闭表情后依赖用户点击 TextArea 才弹键盘，体验不连贯
   *
   * #241 表情面板切换动画：
   *   - 用 this.getUIContext()?.animateTo() 包裹 showEmojiPanel 状态变化（官方推荐用法，对齐 ArkUISample/Animation 示例）
   *   - duration 200ms + Curve.EaseInOut 进出都缓动
   *   - clearFocus/requestFocus 焦点操作放在 animateTo 外部，避免动画期间焦点切换导致布局抖动
   *   - 表情面板外层 Clip(true) 防溢出（在 build() 中已加）
   */
  toggleEmojiPanel(): void {
    if (!this.showEmojiPanel) {
      // 打开表情前先收起键盘（避免键盘+表情同时显示导致布局异常）
      this.getUIContext().getFocusController().clearFocus();
      // clearFocus 在部分输入法下不触发键盘收起，补 stopInputSession 兜底
      try {
        inputMethod.getController().stopInputSession();
      } catch (err) {
        Logger.warn(TAG, `[ReplyBox] stopInputSession failed: ${(err as Error).message}`);
      }
      // 动画包裹状态变化，让表情面板平滑滑出
      this.getUIContext()?.animateTo({
        duration: 200,
        curve: Curve.EaseInOut
      }, () => {
        this.showEmojiPanel = true;
      });
    } else {
      // 关闭表情面板：先动画收起
      this.getUIContext()?.animateTo({
        duration: 200,
        curve: Curve.EaseInOut
      }, () => {
        this.showEmojiPanel = false;
      });
      // 动画结束后让 TextArea 获焦，键盘自动弹出
      // 注意：requestFocus 放在 animateTo 外部，避免动画期间焦点切换造成布局抖动
      try {
        this.getUIContext().getFocusController().requestFocus('replyTextArea');
      } catch (err) {
        // 防御：sheet 销毁竞态下 requestFocus 可能抛错
        Logger.warn(TAG, `[ReplyBox] toggleEmojiPanel requestFocus failed: ${(err as Error).message}`);
      }
    }
  }

  /**
   * 选择图片（photoAccessHelper.PhotoViewPicker，免权限）
   * 上限 = MAX_IMAGE_COUNT - 已选数量
   * 选择后追加到 selectedImages（不去重，对齐 Android 行为）
   */
  async pickImages(): Promise<void> {
    const remainCount: number = MAX_IMAGE_COUNT - this.selectedImages.length;
    if (remainCount <= 0) {
      this.showToast(getResourceString($r('app.string.reply_image_max_reached', MAX_IMAGE_COUNT)));
      return;
    }
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const options: photoAccessHelper.PhotoSelectOptions = new photoAccessHelper.PhotoSelectOptions();
      options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
      options.maxSelectNumber = remainCount;
      const picker: photoAccessHelper.PhotoViewPicker = new photoAccessHelper.PhotoViewPicker();
      const result: photoAccessHelper.PhotoSelectResult = await picker.select(options);
      if (result.photoUris && result.photoUris.length > 0) {
        // 追加到已选列表（spread + 字面量触发 @Local 刷新）
        this.selectedImages = [...this.selectedImages, ...result.photoUris];
      }
    } catch (err) {
      Logger.warn(TAG, `[ReplyBox] pickImages failed: ${(err as Error).message}`);
    }
  }

  /** 移除已选图片 */
  removeImage(index: number): void {
    if (index < 0 || index >= this.selectedImages.length) {
      return;
    }
    const newList: string[] = [];
    for (let i = 0; i < this.selectedImages.length; i++) {
      if (i !== index) {
        newList.push(this.selectedImages[i]);
      }
    }
    this.selectedImages = newList;
  }

  /** 切换原图模式 */
  toggleOriginImage(): void {
    this.isOriginImage = !this.isOriginImage;
  }

  /**
   * 拼接图片引用文本
   * 模板（对齐 Android ReplyPage.kt:323-344）：
   *   #(pic,<picId>,<width>,<height>)
   * 多图用 \n 分隔
   */
  buildImageContent(images: UploadedPicInfo[]): string {
    const lines: string[] = [];
    for (let i = 0; i < images.length; i++) {
      const img: UploadedPicInfo = images[i];
      lines.push(`#(pic,${img.picId},${img.width},${img.height})`);
    }
    return lines.join('\n');
  }

  /**
   * 发送回帖
   * 校验内容非空 → 上传图片（如有）→ 调 TiebaAPI.addPost → 成功后调 onSentSuccess
   * 失败时弹 Toast 提示，不关闭 sheet（用户可修改后重试，已选图片不清空对齐 Android）
   */
  async onSend(): Promise<void> {
    if (this.isSending || this.isUploading) {
      return;
    }
    const trimmed: string = this.content.trim();
    const hasImages: boolean = this.selectedImages.length > 0;
    if (trimmed.length === 0 && !hasImages) {
      this.showToast(getResourceString($r('app.string.reply_empty_content')));
      return;
    }
    if (this.tid <= 0) {
      this.showToast(getResourceString($r('app.string.reply_invalid_params')));
      return;
    }
    // 普通回帖要求 fid + forumName（楼中楼回复时 fid/forumName 可为空，由 postId 标识）
    if (!this.isSubPostReply() && (this.fid <= 0 || this.forumName.length === 0)) {
      this.showToast(getResourceString($r('app.string.reply_invalid_params')));
      return;
    }

    this.isSending = true;

    // 有图片时先上传，再拼接 #(pic,picId,w,h) 文本
    let imageContent: string = '';
    if (hasImages) {
      this.isUploading = true;
      try {
        const uploadedImages: UploadedPicInfo[] = await TiebaAPI.uploadImages(
          this.selectedImages,
          this.forumName,
          this.isOriginImage
        );
        imageContent = this.buildImageContent(uploadedImages);
      } catch (err) {
        const msg: string = (err as Error).message || getResourceString($r('app.string.reply_upload_failed'));
        this.showToast(msg);
        this.isSending = false;
        return;
      } finally {
        this.isUploading = false;
      }
    }

    // 拼接最终 content：楼中楼前缀 + 用户输入 + 图片引用（图片引用用 \n 分隔追加到末尾）
    let finalContent: string = this.buildFinalContent();
    if (imageContent.length > 0) {
      finalContent = finalContent.length > 0
        ? `${finalContent}\n${imageContent}`
        : imageContent;
    }

    // 追加"我的小尾巴"（用户在设置页配置，对齐 Android TiebaLite little_tail）
    try {
      const littleTail: string = await AppStorageManager.getInstance().getString(StringPrefs.LITTLE_TAIL.key, '');
      if (littleTail.length > 0 && finalContent.length > 0) {
        finalContent = `${finalContent}\n${littleTail}`;
      }
    } catch (err) {
      Logger.warn(TAG, `[ReplyBox] load littleTail failed: ${(err as Error).message}`);
    }

    // #121 触感反馈：发送回帖属于强调交互，触发重震动
    VibratorUtil.heavy();
    try {
      const result = await TiebaAPI.addPost({
        content: finalContent,
        tid: this.tid,
        fid: this.fid,
        forumName: this.forumName,
        nameShow: this.nameShow,
        postId: this.postId > 0 ? this.postId : undefined,
        subPostId: this.subPostId > 0 ? this.subPostId : undefined,
        replyUid: this.replyUid > 0 ? this.replyUid : undefined
      });
      if (result.needVcode) {
        this.showToast(getResourceString($r('app.string.reply_need_vcode')));
      } else if (result.pid > 0) {
        this.didSendSuccess = true;
        clearReplyDraft(this.tid, this.postId, this.subPostId);
        this.showToast(getResourceString($r('app.string.reply_success')));
        if (this.onSentSuccess) {
          this.onSentSuccess();
        }
      } else {
        this.showToast(getResourceString($r('app.string.reply_unknown_error')));
      }
    } catch (err) {
      const msg: string = (err as Error).message || getResourceString($r('app.string.reply_failed'));
      this.showToast(msg);
    } finally {
      this.isSending = false;
    }
  }

  @Builder
  EmojiPanel() {
    // 表情面板：Scroll 包裹 Grid，支持滚动（58 个表情 8 列约 8 行，超出 280vp 视口）
    Scroll() {
      Grid() {
        ForEach(this.emoticons, (emoticon: EmoticonInfo, idx: number) => {
          GridItem() {
            Column() {
              Image(EmoticonManager.getEmoticonUrl(emoticon.id))
                .width(32)
                .height(32)
                .objectFit(ImageFit.Contain)
                .alt($r('app.media.startIcon'))
                .backgroundColor($r('app.color.input_background'))
                .borderRadius(6)
                // A5 图片优化：网络表情图异步加载 + 高质量插值缓解锯齿 + 错误兜底
                .syncLoad(false)
                .interpolation(ImageInterpolation.High)
                .onError(() => {
                  // 表情图加载失败静默处理：alt 占位图会自动显示
                })
            }
            .width('100%')
            .aspectRatio(1)
            .justifyContent(FlexAlign.Center)
            .hitTestBehavior(HitTestMode.Block)
            .onClick(() => {
              this.onEmoticonClick(emoticon);
            })
          }
        }, (emoticon: EmoticonInfo, idx: number) => `${emoticon.id}_${idx}`)
      }
      .columnsTemplate('1fr 1fr 1fr 1fr 1fr 1fr 1fr 1fr')
      .rowsGap(8)
      .columnsGap(4)
      .width('100%')
      .padding({ left: 12, right: 12, top: 12, bottom: 12 })
      .backgroundColor($r('app.color.card_background'))
    }
    .scrollable(ScrollDirection.Vertical)
    .scrollBar(BarState.Auto)
    .width('100%')
    .height(280)
    .backgroundColor($r('app.color.card_background'))
    // #241 组件转场动画：animateTo 触发时按此效果过渡
    // OPACITY 透明度从 0→1，translate 从 y:280（下方滑入）→0；退出时反向
    .transition(TransitionEffect.OPACITY
      .animation({ duration: 200, curve: Curve.EaseInOut })
      .combine(TransitionEffect.translate({ y: 280 })
        .animation({ duration: 200, curve: Curve.EaseInOut })))
  }

  /** 已选图片预览面板（横向滚动，每项 72x72 + 删除按钮） */
  @Builder
  SelectedImagesPanel() {
    List({ space: 8 }) {
      ForEach(this.selectedImages, (uri: string, idx: number) => {
        ListItem() {
          Stack() {
            Image(uri)
              .width(72)
              .height(72)
              .objectFit(ImageFit.Cover)
              .borderRadius(6)
              .backgroundColor($r('app.color.input_background'))
              .alt($r('app.media.startIcon'))
              // A5 图片优化：本地已选图片缩略图同步加载避免闪烁 + 自动降采样减少内存
              .syncLoad(true)
              .interpolation(ImageInterpolation.Medium)
              .autoResize(true)
              .onError((err: ImageError) => {
                Logger.error(TAG, `[ReplyBox] image load failed: ${err.message}`);
              })

            // 右上角删除按钮
            Text('×')
              .fontSize(16)
              .fontColor($r('app.color.text_primary'))
              .fontWeight(700)
              .width(20)
              .height(20)
              .textAlign(TextAlign.Center)
              .borderRadius(10)
              .backgroundColor($r('app.color.divider'))
              .position({ x: 56, y: -4 })
              .hitTestBehavior(HitTestMode.Block)
              .onClick(() => this.removeImage(idx))
          }
          .width(72)
          .height(72)
        }
      }, (uri: string, idx: number) => `${uri}_${idx}`)
    }
    .listDirection(Axis.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
    .height(80)
    .padding({ left: 12, right: 12, top: 4, bottom: 4 })
    .backgroundColor($r('app.color.page_background'))
  }

  build() {
    Column() {
      // 顶部手动调高拖拽柄（默认紧凑一般高度，向上拖拽或轻点可调高）
      this.DragResizeHandle()

      // #242 自定义顶栏：关闭按钮 + 标题 + 展开/收起高度按钮 + 发送按钮
      this.TopBar()

      // #243 原帖预览卡片（仅楼中楼场景 originalPost.pid > 0 时显示）
      // 解决"看不到原帖上下文"痛点，点击展开/收起完整正文
      if (this.originalPost.pid > 0) {
        Column() {
          this.OriginalPostPreview()
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 8 })
      }

      // 已选图片预览（有图时显示在 TextArea 上方）
      if (this.selectedImages.length > 0) {
        this.SelectedImagesPanel()
      }

      // 输入区：TextArea 多行输入（默认一般高度 120vp，可手动拖高或点顶栏按钮展开）
      TextArea({ text: $$this.content, placeholder: this.buildPlaceholder() })
        .id('replyTextArea')
        .width('100%')
        .height(this.getEffectiveEditorHeightVp())
        .fontSize(15)
        .fontColor($r('app.color.text_primary'))
        .placeholderColor($r('app.color.text_caption'))
        .placeholderFont({ size: 15 })
        .backgroundColor($r('app.color.page_background'))
        .padding({ left: 16, right: 16, top: 12, bottom: 12 })
        .maxLength(MAX_CONTENT_LENGTH)
        .showCounter(false)
        .onFocus(() => {
          // TextArea 获焦时收起表情面板，避免键盘+表情同时显示
          if (this.showEmojiPanel) {
            this.showEmojiPanel = false;
          }
        })

      // #242 底部工具栏：图片按钮 + 表情按钮 + Blank + 清空 + 原图开关 + 字数提示
      // （回复对象已在顶栏标题清晰呈现，底部工具栏不再拥挤截断）
      Row() {
        // 图片选择按钮
        Row() {
          Image($r('app.media.ic_image'))
            .width(24)
            .height(24)
            .fillColor(this.selectedImages.length > 0
              ? this.themeState.accentText
              : $r('app.color.text_secondary'))
            // A5 图片优化：本地 SVG 小图同步加载避免闪烁
            .syncLoad(true)
            .interpolation(ImageInterpolation.Low)
        }
        .width(40)
        .height(40)
        .justifyContent(FlexAlign.Center)
        .hitTestBehavior(HitTestMode.Block)
        .onClick(() => {
          if (!this.isUploading && !this.isSending) {
            this.pickImages();
          }
        })

        // 表情切换按钮
        Row() {
          Image($r('app.media.ic_emoji'))
            .width(24)
            .height(24)
            .fillColor(this.showEmojiPanel
              ? this.themeState.accentText
              : $r('app.color.text_secondary'))
            // A5 图片优化：本地 SVG 小图同步加载避免闪烁
            .syncLoad(true)
            .interpolation(ImageInterpolation.Low)
        }
        .width(40)
        .height(40)
        .justifyContent(FlexAlign.Center)
        .hitTestBehavior(HitTestMode.Block)
        .onClick(() => this.toggleEmojiPanel())

        Blank()
        // 有草稿/输入内容时提供一键清空入口
        if (this.content.length > 0 && !this.isSending && !this.isUploading) {
          Text($r('app.string.reply_clear_content'))
            .fontSize(12)
            .maxLines(1)
            .flexShrink(0)
            .fontColor($r('app.color.text_secondary'))
            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
            .margin({ right: 4 })
            .hitTestBehavior(HitTestMode.Block)
            .onClick(() => this.clearDraftAndContent())
        }
        // 原图开关（仅有图时显示）
        if (this.selectedImages.length > 0) {
          Text(getResourceString($r('app.string.reply_origin_image')))
            .fontSize(12)
            .maxLines(1)
            .flexShrink(0)
            .fontColor(this.isOriginImage
              ? this.themeState.accentText
              : $r('app.color.text_caption'))
            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
            .borderRadius(4)
            .border({ width: 0.5, color: this.isOriginImage
              ? this.themeState.accentText
              : $r('app.color.divider') })
            .margin({ right: 8 })
            .hitTestBehavior(HitTestMode.Block)
            .onClick(() => this.toggleOriginImage())
        }
        // #242 字数提示移到右侧（接近上限自动变色提醒）
        Text(`${this.content.length}/${MAX_CONTENT_LENGTH}`)
          .fontSize(12)
          .maxLines(1)
          .flexShrink(0)
          .fontColor(this.getCounterColor())
      }
      .width('100%')
      .height(48)
      .padding({ left: 12, right: 12 })
      .alignItems(VerticalAlign.Center)
      .backgroundColor($r('app.color.card_background'))
      .border({ width: { top: 0.5 }, color: $r('app.color.divider') })

      // #241 表情面板（showEmojiPanel=true 时显示，与键盘互斥）
      if (this.showEmojiPanel) {
        this.EmojiPanel()
      }
    }
    .width('100%')
    .backgroundColor($r('app.color.page_background'))
    .clip(true)  // #241 防止动画过程中子组件溢出
    // 手动键盘/手势条避让：键盘弹起时加等高底部 padding，关闭时避让底部手势条
    .padding({ bottom: this.keyboardHeightVp > 0 ? this.keyboardHeightVp : this.safeBottomState.value })
  }

  /**
   * #242 自定义顶栏
   * 替代 bindSheet 系统三件套（title/dragBar/showClose）
   *
   * 布局：[关闭按钮] [标题] [发送按钮]
   * - 关闭按钮：复用 ic_back（向左箭头），点击触发 onClose 回调关闭 sheet
   * - 标题：普通回帖显示"回复主题"，楼中楼回复显示"回复 @用户名"（楼中楼场景 @用户名更具上下文）
   * - 发送按钮：状态联动（默认/发送中/上传图片中/空内容置灰）
   *
   * 视觉规范：
   * - 高度 48vp，背景 card_background，底部 0.5vp divider 分隔线
   * - 标题 fontSize 16 / FontWeight.Medium / text_primary
   * - 发送按钮 fontSize 15 / FontWeight.Medium（与原图开关字重一致）
   * - 子组件背景用 card_background（与父容器一致，避免深色模式黑色遮罩感，参考项目记忆 #237 修复）
   */
  @Builder
  TopBar() {
    Row() {
      // 左侧：关闭按钮（复用 ic_back 向左箭头，sheet 关闭语义等同返回）
      Row() {
        Image($r('app.media.ic_back'))
          .width(24)
          .height(24)
          .fillColor($r('app.color.text_primary'))
          // A5 图片优化：本地 SVG 小图同步加载避免闪烁
          .syncLoad(true)
          .interpolation(ImageInterpolation.Low)
      }
      .width(40)
      .height(40)
      .justifyContent(FlexAlign.Center)
      .hitTestBehavior(HitTestMode.Block)
      .onClick(() => {
        this.onClose?.();
      })

      // 中间：标题（楼中楼场景直接展示"回复 @昵称"，避免挤占底部工具栏）
      Text(this.isSubPostReply() && this.getReplyTargetDisplayName().length > 0
        ? getResourceString($r('app.string.reply_to_user_label', this.getReplyTargetDisplayName()))
        : (this.isSubPostReply()
          ? getResourceString($r('app.string.reply_subpost_title'))
          : getResourceString($r('app.string.reply_thread_title'))))
        .fontSize(15.5)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .padding({ left: 4, right: 4 })

      // 手动展开/收起编辑区高度按钮
      Row() {
        SymbolGlyph(this.isEditorExpanded()
          ? $r('sys.symbol.arrow_down_right_and_arrow_up_left')
          : $r('sys.symbol.arrow_up_left_and_arrow_down_right'))
          .fontSize(17)
          .fontColor([$r('app.color.text_secondary')])
      }
      .width(36)
      .height(36)
      .borderRadius(18)
      .justifyContent(FlexAlign.Center)
      .flexShrink(0)
      .hitTestBehavior(HitTestMode.Block)
      .onClick(() => {
        this.toggleEditorHeight();
      })

      // 右侧：发送按钮
      Text(this.isUploading
        ? getResourceString($r('app.string.reply_uploading_image'))
        : (this.isSending
          ? getResourceString($r('app.string.reply_sending'))
          : getResourceString($r('app.string.reply_send'))))
        .fontSize(15)
        .maxLines(1)
        .flexShrink(0)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.canSend()
          ? this.themeState.accentText
          : $r('app.color.text_caption'))
        .padding({ left: 10, right: 10, top: 6, bottom: 6 })
        .hitTestBehavior(HitTestMode.Block)
        .onClick(() => {
          if (this.canSend()) {
            this.onSend();
          }
        })
    }
    .width('100%')
    .height(48)
    .padding({ left: 8, right: 8 })
    .alignItems(VerticalAlign.Center)
    .backgroundColor($r('app.color.card_background'))
    .border({ width: { bottom: 0.5 }, color: $r('app.color.divider') })
  }

  /**
   * #242 发送按钮可用性判断
   * 可发送条件：有内容（文字或图片）且不在上传中/发送中
   * @returns true 表示发送按钮可点击
   */
  canSend(): boolean {
    return !this.isUploading
      && !this.isSending
      && (this.content.trim().length > 0 || this.selectedImages.length > 0);
  }

  /**
   * #243 原帖预览卡片
   * 仅楼中楼回复场景显示（originalPost.pid > 0）
   *
   * 布局：
   * - 整体：左右 16vp 边距，圆角 8，背景 input_background，padding 12vp，margin top 8vp
   * - 头部 Row：头像 28vp（圆角 14）+ 用户名/楼层号 + 时间（右对齐）
   * - 正文：Text + ForEach(fragments) 渲染富文本（对齐 SubPostsPage 渲染方案）
   *   - 收起态：maxLines(2) + Ellipsis 显示前 2 行
   *   - 展开态：完整显示
   * - 点击整个卡片切换 isOriginalPostExpanded，animateTo 200ms EaseInOut 过渡
   *
   * 视觉规范：
   * - 背景用 input_background（深色模式 #2C2C2E 避免黑色遮罩，参考项目记忆 #237 修复）
   * - 头像 28vp + 圆角 14（圆形）
   * - 用户名 fontSize 13 / Medium / text_primary
   * - 楼层号 #xxx fontSize 12 / text_caption
   * - 时间 fontSize 11 / text_caption
   * - 正文 fontSize 13 / text_primary / lineHeight 20
   */
  @Builder
  OriginalPostPreview() {
    Column() {
      Column() {
        // 头部：头像 + 昵称/楼层 + 时间
        Row() {
          // 头像（28vp 圆形）
          Image(this.originalPost.author.avatar)
            .width(28)
            .height(28)
            .borderRadius(14)
            .backgroundColor($r('app.color.divider'))
            .alt($r('app.media.ic_profile'))
            .objectFit(ImageFit.Cover)
            .syncLoad(true)
            .interpolation(ImageInterpolation.Low)

          // 用户名 + 规范化楼层号
          Column() {
            Text(resolveAuthorDisplayName(this.originalPost.author))
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            if (normalizeFloorNumber(this.originalPost.floor) > 0) {
              Text(`#${normalizeFloorNumber(this.originalPost.floor)}`)
                .fontSize(11.5)
                .fontColor($r('app.color.text_caption'))
                .margin({ top: 1 })
            }
          }
          .alignItems(HorizontalAlign.Start)
          .margin({ left: 8 })
          .layoutWeight(1)

          // 时间（右对齐）
          Text(formatRelativeTime(this.originalPost.createTime))
            .fontSize(11)
            .fontColor($r('app.color.text_caption'))
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        // 正文预览（统一使用 RichContentText，收起态 2 行、展开态完整显示）
        RichContentText({
          fragments: this.originalPost.fragments,
          fallbackText: this.originalPost.content,
          themeState: this.themeState,
          fontSize: 13.5,
          lineHeight: 20,
          textColor: $r('app.color.comment_text'),
          emojiSize: 16,
          maxLines: this.isOriginalPostExpanded ? 0 : 2,
          enableInteraction: false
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
    .padding({ left: 10, right: 12, top: 10, bottom: 10 })
    .borderRadius(RADIUS_SM)
    .backgroundColor($r('app.color.comment_surface'))
    .border({ width: BORDER_HAIRLINE, color: $r('app.color.comment_surface_border') })
    .hitTestBehavior(HitTestMode.Block)
    .onClick(() => this.toggleOriginalPostExpanded())
  }

  /**
   * #243 切换原帖预览卡片展开/收起状态
   * 用 animateTo 包裹状态变化实现平滑过渡
   */
  toggleOriginalPostExpanded(): void {
    this.getUIContext()?.animateTo({
      duration: 200,
      curve: Curve.EaseInOut
    }, () => {
      this.isOriginalPostExpanded = !this.isOriginalPostExpanded;
    });
  }
}
