import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { inputMethod } from '@kit.IMEKit';
import { TiebaAPI } from '../api/TiebaAPI';
import { getResourceString } from '../utils/ResourceUtil';
import { EmoticonManager, EmoticonInfo } from '../utils/EmoticonManager';
import { AppStorageManager } from '../data/AppStorage';
import { StringPrefs } from '../data/PreferenceKeys';
import { UploadedPicInfo } from '../utils/ImageUploader';
import { connectTheme, ThemeState } from '../theme/ThemeManager';
import { RADIUS_SM, RADIUS_PILL, BORDER_HAIRLINE } from '../theme/DesignTokens';
import {
  SafeBottomState,
  KeyboardHeightState,
  connectSafeBottom,
  connectKeyboardHeight
} from '../model/AppStorageV2Models';
import { VibratorUtil } from '../utils/VibratorUtil';
import { PostInfo } from '../model/ForumModels';
import { formatRelativeTime } from '../utils/TimeUtil';
import { RichContentText } from './RichContentText';
import {
  resolveAuthorDisplayName,
  normalizeFloorNumber,
  insertTextAtCursor,
  TextInsertResult,
  MentionCandidate
} from '../utils/CommentRenderUtil';
import { loadReplyDraft, saveReplyDraft, clearReplyDraft } from '../utils/DraftManager';
import { Logger } from '../utils/Logger';

const TAG: string = 'ReplyBox';

/** 回帖内容最大长度（对齐 Android ReplyPage EditText maxLength） */
const MAX_CONTENT_LENGTH: number = 2000;
/** 单次回帖最多图片数（对齐 Android ReplyPage 限制） */
const MAX_IMAGE_COUNT: number = 9;
/** 文本编辑区默认一般高度（约 4 行舒适阅读/输入，支持拖拽顶柄或点击展开手动调高） */
const DEFAULT_EDITOR_HEIGHT_VP: number = 104;
/** 文本编辑区最小/最大高度（vp） */
const MIN_EDITOR_HEIGHT_VP: number = 84;
const MAX_EDITOR_HEIGHT_VP: number = 380;
/** 表情面板默认/最小/最大高度（对齐最近键盘高度，切换无跳动） */
const DEFAULT_PANEL_HEIGHT_VP: number = 276;
const MIN_PANEL_HEIGHT_VP: number = 240;
const MAX_PANEL_HEIGHT_VP: number = 340;
/** 挂载后自动触发初始动作（聚焦键盘/选图）的微小延迟（ms） */
const INIT_ACTION_DELAY_MS: number = 30;

/** 回复框初始打开模式 */
export const REPLY_MODE_KEYBOARD: string = 'keyboard';
export const REPLY_MODE_EMOJI: string = 'emoji';
export const REPLY_MODE_IMAGE: string = 'image';
export const REPLY_MODE_MENTION: string = 'mention';

/**
 * 回复目标参数（父组件统一持有，每次打开回复框时新建实例触发 @Local 刷新）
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
  /** 打开后的初始交互模式：keyboard / emoji / image / mention */
  initialMode: string = REPLY_MODE_KEYBOARD;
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
  /** 楼层号 */
  @Param floor: number = 0;
  /** #243 原帖预览数据（仅楼中楼场景 pid > 0 时显示预览卡片） */
  @Param originalPost: PostInfo = new PostInfo();
  /** 打开后的初始模式（keyboard / emoji / image / mention） */
  @Param initialMode: string = REPLY_MODE_KEYBOARD;
  /** 当前帖子可快捷 @ 的参与者（楼主优先 + 活跃楼层作者） */
  @Param mentionCandidates: MentionCandidate[] = [];

  /** 发送成功回调（父组件用于关闭面板并刷新/定位列表） */
  @Event onSentSuccess?: () => void;
  /** 关闭回调（用户点击关闭/遮罩/返回键时触发） */
  @Event onClose?: () => void;

  /** 输入框内容（不含楼中楼前缀，发送时拼前缀） */
  @Local content: string = '';
  /** 是否正在发送 */
  @Local isSending: boolean = false;
  /** 是否显示表情面板 */
  @Local showEmojiPanel: boolean = false;
  /** 是否显示快捷 @ 候选栏 */
  @Local showMentionBar: boolean = false;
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
  /** 文本编辑区高度（vp）：默认一般高度 104vp，可拖拽顶柄或点展开按钮手动调高 */
  @Local editorHeightVp: number = DEFAULT_EDITOR_HEIGHT_VP;
  /** 记录最近一次真实软键盘高度，用于与表情面板等高无缝切换 */
  @Local lastKnownKeyboardHeightVp: number = DEFAULT_PANEL_HEIGHT_VP;
  /** 全局主窗口键盘与视口高度状态（由 EntryAbility 持久监听，零异步竞态） */
  @Local keyboardState: KeyboardHeightState = connectKeyboardHeight();
  @Local safeBottomState: SafeBottomState = connectSafeBottom();
  @Local themeState: ThemeState = connectTheme();

  /** TextArea 控制器（支持表情/@ 精准光标位置插入与光标回定位） */
  private textAreaController: TextAreaController = new TextAreaController();
  /** 最近一次光标/选区位置（收起键盘切表情面板后依然保持原光标位置） */
  private selectionStart: number = 0;
  private selectionEnd: number = 0;
  /** 拖拽调节高度起始基准值（vp） */
  private dragStartHeightVp: number = DEFAULT_EDITOR_HEIGHT_VP;
  /** 初始动作定时器句柄（aboutToDisappear 时清理） */
  private initActionTimer: number = -1;
  /** 组件销毁标志：异步回调内守卫，避免销毁后写 @Local */
  private isDestroyed: boolean = false;
  /** 是否已成功发送（决定销毁时是否保留未发草稿） */
  private didSendSuccess: boolean = false;

  @Monitor('keyboardState.heightVp')
  onKeyboardHeightChanged(): void {
    const h: number = this.keyboardState.heightVp;
    if (h >= 140) {
      this.lastKnownKeyboardHeightVp = h;
      // 软键盘真正弹起时确保表情面板关闭，杜绝双面板叠高
      if (this.showEmojiPanel) {
        this.showEmojiPanel = false;
      }
    }
  }

  private showToast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message });
    } catch (err) {
      Logger.warn(TAG, `[ReplyBox] showToast failed: ${(err as Error).message}`);
    }
  }

  async aboutToAppear(): Promise<void> {
    this.emoticons = EmoticonManager.getAllEmoticons();
    if (this.keyboardState.heightVp >= 140) {
      this.lastKnownKeyboardHeightVp = this.keyboardState.heightVp;
    }

    // 恢复同回复目标下尚未发送的草稿（防止误关闭导致长回复丢失）
    const savedDraft: string = loadReplyDraft(this.tid, this.postId, this.subPostId);
    if (savedDraft.length > 0 && this.content.length === 0) {
      this.content = savedDraft;
      this.selectionStart = savedDraft.length;
      this.selectionEnd = savedDraft.length;
      this.showToast(getResourceString($r('app.string.reply_draft_restored')));
    }

    // 按入口意图初始化面板状态（表情入口直接开表情，@入口展开候选条，默认拉起键盘）
    if (this.initialMode === REPLY_MODE_EMOJI) {
      this.showEmojiPanel = true;
    } else {
      if (this.initialMode === REPLY_MODE_MENTION && this.mentionCandidates.length > 0) {
        this.showMentionBar = true;
      }
      this.scheduleInitialAction();
    }

    // 读取当前用户显示名（用作 name_show）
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

  /** 组件挂载后执行初始聚焦或打开选图 */
  private scheduleInitialAction(): void {
    if (this.initActionTimer >= 0) {
      clearTimeout(this.initActionTimer);
    }
    this.initActionTimer = setTimeout(() => {
      this.initActionTimer = -1;
      if (this.isDestroyed) {
        return;
      }
      if (this.initialMode === REPLY_MODE_IMAGE) {
        this.pickImages().catch((err: Error) => {
          Logger.warn(TAG, `[ReplyBox] initial pickImages failed: ${err.message}`);
        });
        return;
      }
      this.focusEditor();
    }, INIT_ACTION_DELAY_MS);
  }

  /** 让输入框获焦并恢复光标位置 */
  private focusEditor(): void {
    try {
      this.getUIContext().getFocusController().requestFocus('replyTextArea');
      const targetCaret: number = Math.max(0, Math.min(this.content.length, this.selectionEnd));
      this.textAreaController.caretPosition(targetCaret);
    } catch (err) {
      Logger.warn(TAG, `[ReplyBox] focusEditor failed: ${(err as Error).message}`);
    }
  }

  /** 主动收起系统软键盘与输入框焦点 */
  private dismissKeyboard(): void {
    try {
      this.getUIContext().getFocusController().clearFocus();
    } catch (err) {
      Logger.warn(TAG, `[ReplyBox] clearFocus failed: ${(err as Error).message}`);
    }
    try {
      inputMethod.getController().stopInputSession();
    } catch (err) {
      Logger.warn(TAG, `[ReplyBox] stopInputSession failed: ${(err as Error).message}`);
    }
  }

  /** 是否为楼中楼回复（postId > 0 即为楼中楼场景） */
  isSubPostReply(): boolean {
    return this.postId > 0;
  }

  aboutToDisappear(): void {
    this.isDestroyed = true;
    if (this.initActionTimer >= 0) {
      clearTimeout(this.initActionTimer);
      this.initActionTimer = -1;
    }
    // 未发送成功时自动保存草稿，关闭回看原帖再回来可无缝续写
    if (!this.didSendSuccess) {
      saveReplyDraft(this.tid, this.postId, this.subPostId, this.content);
    }
  }

  /** 被回复用户的可读显示名（优先 nickname，兼容纯 replyUserName） */
  private getReplyTargetDisplayName(): string {
    if (this.originalPost.pid > 0) {
      return resolveAuthorDisplayName(this.originalPost.author, this.replyUserName);
    }
    return this.replyUserName;
  }

  /** 顶部标题文案：明确展示当前是回复主题还是回复某楼某人 */
  private buildHeaderTitle(): string {
    if (this.isSubPostReply()) {
      const targetName: string = this.getReplyTargetDisplayName();
      if (targetName.length > 0) {
        return getResourceString($r('app.string.reply_to_user_label', targetName));
      }
      return getResourceString($r('app.string.reply_subpost_title'));
    }
    return getResourceString($r('app.string.reply_thread_title'));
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
    this.selectionStart = 0;
    this.selectionEnd = 0;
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

  /** 表情面板高度（对齐最近软键盘高度，键盘↔表情无缝原地切换） */
  private getEmojiPanelHeightVp(): number {
    return Math.max(MIN_PANEL_HEIGHT_VP, Math.min(MAX_PANEL_HEIGHT_VP, Math.round(this.lastKnownKeyboardHeightVp)));
  }

  /** 底部键盘/面板区当前总占用高度（vp） */
  private getBottomReservedHeightVp(): number {
    if (this.showEmojiPanel) {
      return this.getEmojiPanelHeightVp() + this.safeBottomState.value;
    }
    return this.keyboardState.heightVp > 0 ? this.keyboardState.heightVp : this.safeBottomState.value;
  }

  /** 计算当前视口与键盘/面板组合下，编辑区可安全展开的最大高度（vp） */
  private getMaxEditorHeightVp(): number {
    const windowH: number = this.keyboardState.windowHeightVp > 0 ? this.keyboardState.windowHeightVp : 820;
    const overhead: number = 22 /* dragHandle */ + 42 /* topBar */ + 52 /* bottomActionBar */ + 12 /* editorMargins */
      + (this.originalPost.pid > 0 ? (this.isOriginalPostExpanded ? 148 : 92) : 0)
      + (this.selectedImages.length > 0 ? 84 : 0)
      + (this.showMentionBar && this.mentionCandidates.length > 0 ? 40 : 0)
      + this.getBottomReservedHeightVp()
      + 84 /* 状态栏 + 顶部可回看原帖留白 */;
    const available: number = windowH - overhead;
    return Math.max(MIN_EDITOR_HEIGHT_VP, Math.min(MAX_EDITOR_HEIGHT_VP, Math.floor(available)));
  }

  /** 当前生效的编辑区高度（自动限制在安全范围内，确保工具栏始终紧贴键盘上方） */
  private getEffectiveEditorHeightVp(): number {
    const maxH: number = this.getMaxEditorHeightVp();
    return Math.max(MIN_EDITOR_HEIGHT_VP, Math.min(this.editorHeightVp, maxH));
  }

  /** 当前编辑区是否处于手动展开态 */
  private isEditorExpanded(): boolean {
    return this.getEffectiveEditorHeightVp() >= DEFAULT_EDITOR_HEIGHT_VP + 56;
  }

  /** 在默认一般高度与展开大高度之间平滑切换 */
  private toggleEditorHeight(): void {
    VibratorUtil.light();
    const targetHeight: number = this.isEditorExpanded()
      ? DEFAULT_EDITOR_HEIGHT_VP
      : Math.max(DEFAULT_EDITOR_HEIGHT_VP + 110, this.getMaxEditorHeightVp());
    this.getUIContext()?.animateTo({
      duration: 200,
      curve: Curve.EaseInOut
    }, () => {
      this.editorHeightVp = targetHeight;
    });
  }

  /** 在当前光标位置精准插入文本片段（表情、@提及），并同步移动光标 */
  private insertSnippetAtCursor(snippet: string): void {
    const res: TextInsertResult = insertTextAtCursor(
      this.content,
      snippet,
      this.selectionStart,
      this.selectionEnd,
      MAX_CONTENT_LENGTH
    );
    this.content = res.content;
    this.selectionStart = res.caret;
    this.selectionEnd = res.caret;
    try {
      this.textAreaController.caretPosition(res.caret);
    } catch (err) {
      Logger.warn(TAG, `[ReplyBox] caretPosition failed: ${(err as Error).message}`);
    }
  }

  /** 顶部手势拖拽调高柄（无 bindSheet 手势冲突，上下拖拽丝滑调高/收起，轻点亦可一键切换） */
  @Builder
  DragResizeHandle() {
    Row() {
      Row()
        .width(38)
        .height(4)
        .borderRadius(RADIUS_PILL)
        .backgroundColor($r('app.color.comment_accent_bar'))
    }
    .width('100%')
    .height(22)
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

  /** 表情点击：在光标位置插入 #(表情名) */
  onEmoticonClick(emoticon: EmoticonInfo): void {
    const mark: string = EmoticonManager.buildEmoticonMark(emoticon.name);
    this.insertSnippetAtCursor(mark);
  }

  /** 快捷 @ 点击：若无候选人则直接输入 @，有候选人则展开/收起参与者栏 */
  onMentionButtonClick(): void {
    VibratorUtil.light();
    if (this.mentionCandidates.length === 0) {
      this.insertSnippetAtCursor('@');
      this.focusEditor();
      return;
    }
    this.getUIContext()?.animateTo({
      duration: 180,
      curve: Curve.EaseInOut
    }, () => {
      this.showMentionBar = !this.showMentionBar;
    });
  }

  /** 点击快捷 @ 候选人芯片：在光标处插入 "@昵称 " */
  onMentionCandidateClick(candidate: MentionCandidate): void {
    VibratorUtil.light();
    this.insertSnippetAtCursor(`@${candidate.displayName} `);
    this.getUIContext()?.animateTo({
      duration: 160,
      curve: Curve.EaseInOut
    }, () => {
      this.showMentionBar = false;
    });
    if (!this.showEmojiPanel) {
      this.focusEditor();
    }
  }

  /** 切换表情面板与系统键盘（等高无缝切换，工具栏原地不动） */
  toggleEmojiPanel(): void {
    VibratorUtil.light();
    if (!this.showEmojiPanel) {
      this.dismissKeyboard();
      this.getUIContext()?.animateTo({
        duration: 180,
        curve: Curve.EaseInOut
      }, () => {
        this.showEmojiPanel = true;
      });
    } else {
      this.getUIContext()?.animateTo({
        duration: 180,
        curve: Curve.EaseInOut
      }, () => {
        this.showEmojiPanel = false;
      });
      this.focusEditor();
    }
  }

  /**
   * 选择图片（photoAccessHelper.PhotoViewPicker，免权限）
   */
  async pickImages(): Promise<void> {
    const remainCount: number = MAX_IMAGE_COUNT - this.selectedImages.length;
    if (remainCount <= 0) {
      this.showToast(getResourceString($r('app.string.reply_image_max_reached', MAX_IMAGE_COUNT)));
      return;
    }
    try {
      const options: photoAccessHelper.PhotoSelectOptions = new photoAccessHelper.PhotoSelectOptions();
      options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
      options.maxSelectNumber = remainCount;
      const picker: photoAccessHelper.PhotoViewPicker = new photoAccessHelper.PhotoViewPicker();
      const result: photoAccessHelper.PhotoSelectResult = await picker.select(options);
      if (!this.isDestroyed && result.photoUris && result.photoUris.length > 0) {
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

  /** 拼接图片引用文本 #(pic,<picId>,<width>,<height>) */
  buildImageContent(images: UploadedPicInfo[]): string {
    const lines: string[] = [];
    for (let i = 0; i < images.length; i++) {
      const img: UploadedPicInfo = images[i];
      lines.push(`#(pic,${img.picId},${img.width},${img.height})`);
    }
    return lines.join('\n');
  }

  /** 发送回帖 */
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

    // 拼接最终 content：楼中楼前缀 + 用户输入 + 图片引用
    let finalContent: string = this.buildFinalContent();
    if (imageContent.length > 0) {
      finalContent = finalContent.length > 0
        ? `${finalContent}\n${imageContent}`
        : imageContent;
    }

    // 追加"我的小尾巴"
    try {
      const littleTail: string = await AppStorageManager.getInstance().getString(StringPrefs.LITTLE_TAIL.key, '');
      if (littleTail.length > 0 && finalContent.length > 0) {
        finalContent = `${finalContent}\n${littleTail}`;
      }
    } catch (err) {
      Logger.warn(TAG, `[ReplyBox] load littleTail failed: ${(err as Error).message}`);
    }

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
        this.dismissKeyboard();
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

  /** 发送按钮可用性判断 */
  canSend(): boolean {
    return !this.isUploading
      && !this.isSending
      && (this.content.trim().length > 0 || this.selectedImages.length > 0);
  }

  /** 发送按钮文案 */
  private getSendButtonLabel(): string {
    if (this.isUploading) {
      return getResourceString($r('app.string.reply_uploading_image'));
    }
    if (this.isSending) {
      return getResourceString($r('app.string.reply_sending'));
    }
    return getResourceString($r('app.string.reply_send'));
  }

  /** 快捷 @ 参与者横向选择条（点击即可在光标处插入 @昵称） */
  @Builder
  MentionBar() {
    Row({ space: 6 }) {
      Text($r('app.string.reply_mention_bar_title'))
        .fontSize(11.5)
        .fontColor($r('app.color.text_caption'))
        .flexShrink(0)
        .maxLines(1)

      List({ space: 6 }) {
        ForEach(this.mentionCandidates, (candidate: MentionCandidate, idx: number) => {
          ListItem() {
            Row({ space: 4 }) {
              if (candidate.isOp) {
                Text($r('app.string.reply_mention_op_tag'))
                  .fontSize(10)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.themeState.accentText)
                  .maxLines(1)
              }
              Text(`@${candidate.displayName}`)
                .fontSize(12)
                .fontColor($r('app.color.text_primary'))
                .maxLines(1)
            }
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .borderRadius(RADIUS_PILL)
            .backgroundColor(candidate.isOp ? this.themeState.badgeBg : $r('app.color.input_background'))
            .hitTestBehavior(HitTestMode.Block)
            .onClick(() => {
              this.onMentionCandidateClick(candidate);
            })
          }
        }, (candidate: MentionCandidate, idx: number) => `${candidate.uid}_${candidate.displayName}_${idx}`)
      }
      .listDirection(Axis.Horizontal)
      .scrollBar(BarState.Off)
      .layoutWeight(1)
      .height(30)
    }
    .width('100%')
    .height(38)
    .padding({ left: 14, right: 14 })
    .alignItems(VerticalAlign.Center)
    .backgroundColor($r('app.color.card_background'))
  }

  @Builder
  EmojiPanel() {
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
                .syncLoad(false)
                .interpolation(ImageInterpolation.High)
                .onError(() => { /* 表情图加载失败静默处理 */ })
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
      .padding({ left: 12, right: 12, top: 10, bottom: 10 })
      .backgroundColor($r('app.color.card_background'))
    }
    .scrollable(ScrollDirection.Vertical)
    .scrollBar(BarState.Auto)
    .width('100%')
    .height(this.getEmojiPanelHeightVp())
    .backgroundColor($r('app.color.card_background'))
    .border({ width: { top: BORDER_HAIRLINE }, color: $r('app.color.divider') })
  }

  /** 已选图片预览面板（横向滚动，每项 68x68 + 删除按钮） */
  @Builder
  SelectedImagesPanel() {
    List({ space: 8 }) {
      ForEach(this.selectedImages, (uri: string, idx: number) => {
        ListItem() {
          Stack() {
            Image(uri)
              .width(68)
              .height(68)
              .objectFit(ImageFit.Cover)
              .borderRadius(8)
              .backgroundColor($r('app.color.input_background'))
              .alt($r('app.media.startIcon'))
              .syncLoad(true)
              .interpolation(ImageInterpolation.Medium)
              .autoResize(true)
              .onError((err: ImageError) => {
                Logger.error(TAG, `[ReplyBox] image load failed: ${err.message}`);
              })

            Text('×')
              .fontSize(14)
              .fontColor(Color.White)
              .fontWeight(FontWeight.Bold)
              .width(20)
              .height(20)
              .textAlign(TextAlign.Center)
              .borderRadius(10)
              .backgroundColor('rgba(0, 0, 0, 0.58)')
              .position({ x: 50, y: -2 })
              .hitTestBehavior(HitTestMode.Block)
              .onClick(() => this.removeImage(idx))
          }
          .width(68)
          .height(68)
        }
      }, (uri: string, idx: number) => `${uri}_${idx}`)
    }
    .listDirection(Axis.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
    .height(78)
    .padding({ left: 14, right: 14, top: 4, bottom: 4 })
    .backgroundColor($r('app.color.card_background'))
  }

  /** 紧凑顶栏：关闭按钮 + 回复对象标题 + 手动展开/收起按钮 */
  @Builder
  TopBar() {
    Row() {
      // 关闭按钮
      Row() {
        SymbolGlyph($r('sys.symbol.xmark'))
          .fontSize(18)
          .fontColor([$r('app.color.text_secondary')])
      }
      .width(36)
      .height(36)
      .borderRadius(18)
      .justifyContent(FlexAlign.Center)
      .flexShrink(0)
      .hitTestBehavior(HitTestMode.Block)
      .onClick(() => {
        this.dismissKeyboard();
        this.onClose?.();
      })

      // 回复目标标题
      Text(this.buildHeaderTitle())
        .fontSize(14.5)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .padding({ left: 6, right: 6 })

      // 手动展开/收起高度按钮（带清晰短标签，避免用户不知道可以调高）
      Row({ space: 3 }) {
        SymbolGlyph(this.isEditorExpanded()
          ? $r('sys.symbol.arrow_down_right_and_arrow_up_left')
          : $r('sys.symbol.arrow_up_left_and_arrow_down_right'))
          .fontSize(13)
          .fontColor([$r('app.color.text_secondary')])
        Text(this.isEditorExpanded()
          ? $r('app.string.reply_resize_collapse_short')
          : $r('app.string.reply_resize_expand_short'))
          .fontSize(11.5)
          .fontColor($r('app.color.text_secondary'))
          .maxLines(1)
      }
      .height(28)
      .padding({ left: 9, right: 9 })
      .borderRadius(RADIUS_PILL)
      .backgroundColor($r('app.color.input_background'))
      .alignItems(VerticalAlign.Center)
      .flexShrink(0)
      .hitTestBehavior(HitTestMode.Block)
      .onClick(() => {
        this.toggleEditorHeight();
      })
    }
    .width('100%')
    .height(42)
    .padding({ left: 10, right: 12 })
    .alignItems(VerticalAlign.Center)
    .backgroundColor($r('app.color.card_background'))
  }

  /**
   * 底部操作栏（紧贴软键盘/表情面板上方，单手拇指可直达）：
   * [图片(含数量角标)] [表情/键盘切换] [@] [Blank] [原图] [清空] [字数] [发送胶囊按钮]
   */
  @Builder
  BottomActionBar() {
    Row({ space: 2 }) {
      // 图片选择按钮
      Stack({ alignContent: Alignment.TopEnd }) {
        Row() {
          Image($r('app.media.ic_image'))
            .width(22)
            .height(22)
            .fillColor(this.selectedImages.length > 0
              ? this.themeState.accentText
              : $r('app.color.text_secondary'))
            .syncLoad(true)
            .interpolation(ImageInterpolation.Low)
        }
        .width(38)
        .height(38)
        .justifyContent(FlexAlign.Center)

        if (this.selectedImages.length > 0) {
          Text(`${this.selectedImages.length}`)
            .fontSize(9.5)
            .fontWeight(FontWeight.Bold)
            .fontColor(Color.White)
            .padding({ left: 4, right: 4, top: 1, bottom: 1 })
            .borderRadius(8)
            .backgroundColor(this.themeState.primary)
            .margin({ top: 2, right: 1 })
        }
      }
      .width(38)
      .height(38)
      .flexShrink(0)
      .hitTestBehavior(HitTestMode.Block)
      .onClick(() => {
        if (!this.isUploading && !this.isSending) {
          this.pickImages();
        }
      })

      // 表情 / 键盘切换按钮
      Row() {
        if (this.showEmojiPanel) {
          SymbolGlyph($r('sys.symbol.keyboard'))
            .fontSize(22)
            .fontColor([this.themeState.accentText])
        } else {
          Image($r('app.media.ic_emoji'))
            .width(22)
            .height(22)
            .fillColor($r('app.color.text_secondary'))
            .syncLoad(true)
            .interpolation(ImageInterpolation.Low)
        }
      }
      .width(38)
      .height(38)
      .justifyContent(FlexAlign.Center)
      .flexShrink(0)
      .hitTestBehavior(HitTestMode.Block)
      .onClick(() => this.toggleEmojiPanel())

      // 快捷 @ 按钮
      Row() {
        Image($r('app.media.ic_mention'))
          .width(21)
          .height(21)
          .fillColor(this.showMentionBar
            ? this.themeState.accentText
            : $r('app.color.text_secondary'))
          .syncLoad(true)
          .interpolation(ImageInterpolation.Low)
      }
      .width(38)
      .height(38)
      .justifyContent(FlexAlign.Center)
      .flexShrink(0)
      .hitTestBehavior(HitTestMode.Block)
      .onClick(() => this.onMentionButtonClick())

      Blank()

      // 原图开关（仅有图时显示）
      if (this.selectedImages.length > 0) {
        Text(getResourceString($r('app.string.reply_origin_image')))
          .fontSize(11.5)
          .maxLines(1)
          .flexShrink(0)
          .fontColor(this.isOriginImage
            ? this.themeState.accentText
            : $r('app.color.text_caption'))
          .padding({ left: 7, right: 7, top: 4, bottom: 4 })
          .borderRadius(RADIUS_PILL)
          .border({
            width: 0.5,
            color: this.isOriginImage ? this.themeState.accentText : $r('app.color.divider')
          })
          .margin({ right: 4 })
          .hitTestBehavior(HitTestMode.Block)
          .onClick(() => this.toggleOriginImage())
      }

      // 一键清空（有文字时显示）
      if (this.content.length > 0 && !this.isSending && !this.isUploading) {
        Text($r('app.string.reply_clear_content'))
          .fontSize(12)
          .maxLines(1)
          .flexShrink(0)
          .fontColor($r('app.color.text_secondary'))
          .padding({ left: 6, right: 6, top: 4, bottom: 4 })
          .hitTestBehavior(HitTestMode.Block)
          .onClick(() => this.clearDraftAndContent())
      }

      // 字数统计（输入文字后显示，保持空态简洁）
      if (this.content.length > 0) {
        Text(`${this.content.length}/${MAX_CONTENT_LENGTH}`)
          .fontSize(11)
          .maxLines(1)
          .flexShrink(0)
          .fontColor(this.getCounterColor())
          .margin({ right: 6 })
      }

      // 主发送胶囊按钮（单手拇指热区，状态清晰醒目）
      Row() {
        Text(this.getSendButtonLabel())
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.canSend() ? Color.White : $r('app.color.text_caption'))
          .maxLines(1)
      }
      .height(34)
      .padding({ left: 16, right: 16 })
      .borderRadius(RADIUS_PILL)
      .backgroundColor(this.canSend() ? this.themeState.primary : $r('app.color.input_background'))
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)
      .flexShrink(0)
      .hitTestBehavior(HitTestMode.Block)
      .onClick(() => {
        if (this.canSend()) {
          this.onSend();
        }
      })
    }
    .width('100%')
    .height(52)
    .padding({ left: 10, right: 12 })
    .alignItems(VerticalAlign.Center)
    .backgroundColor($r('app.color.card_background'))
  }

  /**
   * #243 原帖预览卡片（仅楼中楼回复场景显示）
   */
  @Builder
  OriginalPostPreview() {
    Column() {
      Column() {
        Row() {
          Image(this.originalPost.author.avatar)
            .width(26)
            .height(26)
            .borderRadius(13)
            .backgroundColor($r('app.color.divider'))
            .alt($r('app.media.ic_profile'))
            .objectFit(ImageFit.Cover)
            .syncLoad(true)
            .interpolation(ImageInterpolation.Low)

          Column() {
            Text(resolveAuthorDisplayName(this.originalPost.author))
              .fontSize(12.5)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            if (normalizeFloorNumber(this.originalPost.floor) > 0) {
              Text(`#${normalizeFloorNumber(this.originalPost.floor)}`)
                .fontSize(11)
                .fontColor($r('app.color.text_caption'))
            }
          }
          .alignItems(HorizontalAlign.Start)
          .margin({ left: 8 })
          .layoutWeight(1)

          Text(formatRelativeTime(this.originalPost.createTime))
            .fontSize(11)
            .fontColor($r('app.color.text_caption'))
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        RichContentText({
          fragments: this.originalPost.fragments,
          fallbackText: this.originalPost.content,
          themeState: this.themeState,
          fontSize: 13,
          lineHeight: 19,
          textColor: $r('app.color.comment_text'),
          emojiSize: 16,
          maxLines: this.isOriginalPostExpanded ? 0 : 2,
          enableInteraction: false
        })
          .margin({ top: 6 })
      }
      .width('100%')
      .padding({ left: 10 })
      .border({
        width: { left: 2.5 },
        color: $r('app.color.comment_accent_bar')
      })
    }
    .width('100%')
    .padding({ left: 10, right: 12, top: 8, bottom: 8 })
    .borderRadius(RADIUS_SM)
    .backgroundColor($r('app.color.comment_surface'))
    .border({ width: BORDER_HAIRLINE, color: $r('app.color.comment_surface_border') })
    .hitTestBehavior(HitTestMode.Block)
    .onClick(() => this.toggleOriginalPostExpanded())
  }

  toggleOriginalPostExpanded(): void {
    this.getUIContext()?.animateTo({
      duration: 200,
      curve: Curve.EaseInOut
    }, () => {
      this.isOriginalPostExpanded = !this.isOriginalPostExpanded;
    });
  }

  build() {
    Column() {
      // 顶部拖拽调高柄（无 bindSheet 冲突，可自由拖高/拉矮）
      this.DragResizeHandle()

      // 紧凑顶栏：关闭 + 回复目标 + 展开/收起按钮
      this.TopBar()

      // 楼中楼原帖引用预览
      if (this.originalPost.pid > 0) {
        Column() {
          this.OriginalPostPreview()
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 2, bottom: 6 })
      }

      // 已选图片预览条
      if (this.selectedImages.length > 0) {
        this.SelectedImagesPanel()
      }

      // 快捷 @ 参与者横向条
      if (this.showMentionBar && this.mentionCandidates.length > 0) {
        this.MentionBar()
      }

      // 圆角输入卡片（默认一般高度 104vp，支持拖拽或一键展开）
      Column() {
        TextArea({
          text: $$this.content,
          placeholder: this.buildPlaceholder(),
          controller: this.textAreaController
        })
          .id('replyTextArea')
          .width('100%')
          .height(this.getEffectiveEditorHeightVp())
          .fontSize(15)
          .fontColor($r('app.color.text_primary'))
          .placeholderColor($r('app.color.text_caption'))
          .placeholderFont({ size: 15 })
          .backgroundColor($r('app.color.input_background'))
          .borderRadius(12)
          .padding({ left: 12, right: 12, top: 10, bottom: 10 })
          .maxLength(MAX_CONTENT_LENGTH)
          .showCounter(false)
          .onTextSelectionChange((start: number, end: number) => {
            this.selectionStart = start;
            this.selectionEnd = end;
          })
          .onFocus(() => {
            if (this.showEmojiPanel) {
              this.showEmojiPanel = false;
            }
          })
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 4, bottom: 4 })
      .backgroundColor($r('app.color.card_background'))

      // 底部操作栏（紧贴键盘上方，发送按钮在右下角拇指热区）
      this.BottomActionBar()

      // 底部表情面板或软键盘精确占位区（彻底杜绝键盘遮挡回复框）
      if (this.showEmojiPanel) {
        this.EmojiPanel()
        Row()
          .width('100%')
          .height(this.safeBottomState.value)
          .backgroundColor($r('app.color.card_background'))
      } else {
        Row()
          .width('100%')
          .height(this.keyboardState.heightVp > 0 ? this.keyboardState.heightVp : this.safeBottomState.value)
          .backgroundColor($r('app.color.card_background'))
      }
    }
    .width('100%')
    .backgroundColor($r('app.color.card_background'))
    .borderRadius({ topLeft: 18, topRight: 18 })
    .border({ width: { top: BORDER_HAIRLINE }, color: $r('app.color.divider') })
    .clip(true)
    // 注意：不能用 HitTestMode.Block（会屏蔽 TextArea/发送/关闭等全部子组件触控），
    // 用默认 HitTestMode + 空 onClick 拦截穿透到背景遮罩的点击即可
    .onClick(() => {})
  }
}
