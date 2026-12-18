// BrowserPage：最小可用的单窗口浏览体验 + 新标签页 Homepage。

import webview from '@ohos.web.webview';
import { common } from '@kit.AbilityKit';
import { print } from '@kit.BasicServicesKit';
import { picker, fileIo as fs } from '@kit.CoreFileKit';
import { KeyCode } from '@kit.InputKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { TabBar, TabContextMenuPosition, TabFaviconPresentation } from '../components/TabBar';
import { NavigationBar } from '../components/NavigationBar';
import { AddressBar } from '../components/AddressBar';
import { ADDRESS_BAR_INPUT_ID } from '../components/AddressBar';
import { AddressSuggestionPanel } from '../components/AddressSuggestionPanel';
import { DownloadStatusButton } from '../components/DownloadStatusButton';
import { PermissionDialog } from '../components/PermissionDialog';
import { BrowserMenu, BrowserMenuItem, BrowserSubMenuState } from '../components/BrowserMenu';
import { BrowserContextMenu, BrowserContextMenuItem } from '../components/BrowserContextMenu';
import { BookmarkBar } from '../components/BookmarkBar';
import { BrowserHome } from './BrowserHome';
import { SettingsShellPage } from './SettingsShellPage';
import { BrowserErrorPage } from '../components/BrowserErrorPage';
import { BrowserPageViewModel, BrowserPageViewState } from '../viewmodels/BrowserPageViewModel';
import {
  appLifecycleEvents,
  AppLifecyclePayload,
  memoryPressureEvents,
  MemoryPressurePayload,
  getCurrentMemoryPressureLevel,
} from '../../runtime/nativeEventBus';
import { WebRuntime, WebViewManager } from '../../runtime/webViewManager';
import {
  TabMediaBridge,
  TAB_MEDIA_BRIDGE_NAME,
  TAB_MEDIA_MONITOR_SCRIPT,
  TAB_MEDIA_PLAYING_METHOD,
} from '../../runtime/tabMediaMonitor';
import {
  TAB_MIC_BRIDGE_NAME,
  TAB_MIC_METHODS,
} from '../../runtime/tabMicMonitor';
import { WEB_MIC_GUM_POLYFILL } from '../../runtime/webMicGumPolyfill';
import { AppliedCookieSettings, AppliedWebSettings, WebSettingsAdapter } from '../../runtime/webSettingsAdapter';
import { AppRoute, AppRouter } from '../../core/appRouter';
import { BrowserSettings, SettingsManager } from '../../core/settingsManager';
import { BrowserShortcutAction, ShortcutManager } from '../../core/shortcutManager';
import { WindowManager } from '../../core/windowManager';
import { WindowTitleButtonRectInfo } from '../../integration/windowService';
import { Tab, TabId } from '../../core/types';
import { BookmarkItem, BookmarkManager, BookmarkTreeNode } from '../../core/bookmarkManager';
import { cloneFaviconPixelMap, encodeFaviconDataUri, normalizeFaviconCacheKey } from '../../core/faviconService';
import {
  extractUrlScheme,
  isExternalAppSchemeUrl,
  isSameHttpDocumentUrl,
  isSameHttpNavigationUrl,
} from '../../core/urlNormalizer';
import { PermissionManager, SITE_PERMISSION_PROMPT_ENABLED } from '../../core/permissionManager';
import {
  extractSiteOriginFromUrl,
  getSitePermissionMessage,
  getSitePermissionTitle,
  mapProtectedResourceToSitePermissionType,
  SitePermissionRequest,
  SitePermissionType,
} from '../../core/permissionTypes';
import { PermissionService } from '../../integration/permissionService';
import { ClipboardService } from '../../integration/clipboardService';
import { DownloadSettingsService } from '../../integration/downloadSettingsService';
import { AddressBarService } from '../../core/addressBarService';
import { AddressSuggestion } from '../../core/addressSuggestionTypes';
import { DownloadManager } from '../../core/downloadManager';
import {
  buildImageDownloadFileName,
  createIdleDownloadIndicatorSnapshot,
  DownloadIndicatorSnapshot,
  DownloadTask,
  extractFileNameFromContentDisposition,
  inferImageMimeType,
} from '../../core/downloadTypes';
import { PrivateSessionCoordinator } from '../../core/privateSessionCoordinator';
import { UaManager, UaMode } from '../../core/uaManager';
import {
  BrowserWebErrorKind,
  BrowserResponseHeader,
  BrowserWebErrorState,
  clearBrowserWebError,
  createBrowserWebError,
  findBrowserWebError,
  hasHttpResponseBody,
  isCurrentMainFrameNavigation,
  upsertBrowserWebError,
} from '../../core/browserWebError';
import {
  WebNavigationLifecycleState,
  acceptWebPageBegin,
  canCompleteWebNavigation,
  canFailWebNavigation,
  completeWebNavigation,
  createWebNavigationLifecycleState,
  enterWebNavigationHome,
  failWebNavigation,
  startWebNavigation,
  stopWebNavigation,
} from '../../core/webNavigationLifecycle';

const EMPTY_PERMISSION_REQUEST: SitePermissionRequest = {
  requestId: '',
  origin: '',
  permissionType: 'location',
  title: '站点权限请求',
  message: '',
  allowRememberChoice: true,
  rememberChoiceDefault: false,
  isSecureContext: true,
  requestedAt: 0,
};

const EMPTY_BROWSER_SUB_MENU_STATE: BrowserSubMenuState = {
  visible: false,
  items: [],
  activeItemId: '',
  anchorX: 0,
  anchorY: 0,
  menuWidth: 220,
};

const TAB_SEARCH_INPUT_ID: string = 'browser_tab_search_input';
const FAVICON_LOG_DOMAIN: number = 0x0000;
const FAVICON_LOG_TAG: string = 'FaviconTrace';
const NAVIGATION_LOG_TAG: string = 'NavigationTrace';
const WEB_DIALOG_LOG_TAG: string = 'WebDialogTrace';
const WEB_WINDOW_LOG_TAG: string = 'WebWindowTrace';
const DOWNLOAD_LOG_TAG: string = 'DownloadTrace';
const FAVICON_RELEASE_DELAY_MS: number = 100;
const NAVIGATION_STATE_SETTLE_MS: number = 500;
// App-side safety net for the tab media state. The in-page monitor pushes every
// change, so this sweep only exists to repair a missed or throttled report.
const MEDIA_STATE_PROBE_INTERVAL_MS: number = 2000;
interface ControllerNavigationState {
  canGoBack: boolean;
  canGoForward: boolean;
  hasHistorySnapshot: boolean;
  accessBackward: boolean;
  accessForward: boolean;
  accessBackwardKnown: boolean;
  accessForwardKnown: boolean;
  historyIndex: number;
  historySize: number;
  historyUrl: string;
}

type RuntimeFaviconSource = 'fallback' | 'callback';
type PendingNativeNavigation = 'back' | 'forward';
type JavaScriptDialogKind = 'alert' | 'confirm' | 'prompt' | 'beforeunload';

interface PendingJavaScriptDialog {
  tabId: string;
  runtimeRevision: number;
  kind: JavaScriptDialogKind;
  url: string;
  message: string;
  defaultValue: string;
  result: JsResult;
}

interface TabWebRuntimeState {
  runtimeRevision: number;
  navigationRevision: number;
  navigationUrl: string;
  controllerAttached: boolean;
  pendingUrl: string;
  requestedUrl: string;
  committedUrl: string;
  loadedUrl: string;
  lastError: string;
  navigationLifecycle: WebNavigationLifecycleState;
  updatedAt: number;
}

interface WebResourceErrorInfo {
  code: string;
  info: string;
}

interface ContextMenuCommandState {
  tabId: string;
  result: WebContextMenuResult;
  linkUrl: string;
  sourceUrl: string;
  selectionText: string;
}

interface ContextMenuResolution {
  items: BrowserContextMenuItem[];
  linkUrl: string;
  sourceUrl: string;
  selectionText: string;
}

interface ContextMenuPosition {
  x: number;
  y: number;
}

interface WebPointerPosition {
  x: number;
  y: number;
}

interface PendingSourceViewer {
  document: string;
  baseUrl: string;
  historyUrl: string;
}

interface BookmarkEditFolderOption {
  id: string;
  label: string;
}

@Component
export struct BrowserPage {
  private webViewManager: WebViewManager = new WebViewManager();
  private shortcutManager: ShortcutManager = new ShortcutManager();
  private windowManager: WindowManager = WindowManager.getInstance();
  private viewModel: BrowserPageViewModel = new BrowserPageViewModel();
  private bookmarkManager: BookmarkManager = BookmarkManager.getInstance();
  private permissionManager: PermissionManager = PermissionManager.getInstance();
  private permissionService: PermissionService = new PermissionService();
  private clipboardService: ClipboardService = new ClipboardService();
  private addressBarService: AddressBarService = new AddressBarService();
  private downloadManager: DownloadManager = DownloadManager.getInstance();
  private downloadSettingsService: DownloadSettingsService = new DownloadSettingsService();
  // Star's bottom-right corner in window vp coordinates (from onAreaChange).
  private starAnchorRight: number = 0;
  private starAnchorBottom: number = 0;
  private privateSessionCoordinator: PrivateSessionCoordinator = PrivateSessionCoordinator.getInstance();
  private privateSessionOwnerId: string = this.privateSessionCoordinator.createOwnerId('browser-page');
  private privateSessionOwnerActive: boolean = false;
  private webSettingsAdapter: WebSettingsAdapter = new WebSettingsAdapter();
  private uaManager: UaManager = new UaManager();
  private addressSuggestionRequestId: number = 0;
  private webRuntimeStateByTabId: Map<string, TabWebRuntimeState> = new Map();
  // ArkWeb updates its back/forward list slightly after PageEnd. During this
  // short settling window, a native snapshot may still describe the previous
  // document and must not clear an app-confirmed navigation direction.
  private navigationStateSettlingUntilByTabId: Map<string, number> = new Map();
  private pendingNativeNavigationByTabId: Map<string, PendingNativeNavigation> = new Map();
  // Monotonic command tokens prevent an old timeout from clearing a newer
  // back/forward request on the same tab.
  private nativeNavigationCommandSequenceByTabId: Map<string, number> = new Map();
  private nativeNavigationCommandTokenByTabId: Map<string, number> = new Map();
  // A navigation command belongs to the WebView runtime that accepted it.
  // Runtime recreation (UA switch, detach/re-attach, renderer recovery) must
  // invalidate the command instead of blocking the new controller.
  private nativeNavigationCommandRuntimeRevisionByTabId: Map<string, number> = new Map();
  private nativeNavigationInitialUrlByTabId: Map<string, string> = new Map();
  private nativeNavigationTargetUrlByTabId: Map<string, string> = new Map();
  // “清除浏览数据”触发的标签页自动刷新不应把 URL 重新写回历史库，否则刚清空的
  // 历史会被刷新动作当场重建。清理信号到来时登记，recordTabPageHistory 消费一次
  // 即跳过。值为 string 化的 tabId，与上方 per-tab Map 的键保持一致。
  private skipNextHistoryRecordTabIds: Set<string> = new Set();
  private runtimeFaviconRevision: number = 0;
  // Encoded favicon data is kept per tab so bookmark creation can use the
  // real icon even when the asynchronous image encoding has completed first.
  private faviconDataUriByTabId: Map<string, string> = new Map();
  // The encoded image is shared by URL only. PixelMaps remain per-tab because
  // ArkWeb/ArkUI can release or recycle a PixelMap independently.
  private faviconDataUriByUrl: Map<string, string> = new Map();
  private faviconGenerationByTabId: Map<string, number> = new Map();
  // An explicit navigation starts favicon invalidation before ArkWeb emits
  // PAGE_BEGIN. Track that hand-off so one document gets one generation.
  private faviconGenerationExpectedUrlByTabId: Map<string, string> = new Map();
  private faviconGenerationAwaitingPageBeginByTabId: Map<string, boolean> = new Map();
  // The Web callback can deliver a favicon before onPageBegin. Record the
  // navigation it belongs to so PageBegin does not clear a valid new icon.
  private runtimeFaviconUrlByTabId: Map<string, string> = new Map();
  // Keep the source explicit. A fallback PixelMap is provisional and must be
  // replaceable by ArkWeb's later callback for the same navigation.
  private runtimeFaviconSourceByTabId: Map<string, RuntimeFaviconSource> = new Map();
  // Keep the copied PixelMap available as a tab-bar fallback for the lifetime
  // of its document. Retain its navigation while the PNG round-trip is in
  // flight so an early favicon callback is not discarded by PageBegin.
  private pendingFaviconUrlByTabId: Map<string, string> = new Map();
  // A single navigation can emit several favicon callbacks. Keep only the
  // newest asynchronous encoding result for each tab.
  private faviconCaptureSequenceByTabId: Map<string, number> = new Map();
  private pendingNavigationGeneration: number = 0;
  // Session restoration is asynchronous. Any user interaction that changes
  // the current browser state must invalidate the pending restore result so
  // a late preferences callback cannot overwrite the user's newer choice.
  private startupRestoreGeneration: number = 0;
  private startupRestorePending: boolean = false;
  private startupRestoreApplying: boolean = false;
  // Async settings/session callbacks and delayed navigation refreshes must not
  // touch a page instance after it has left the navigation stack.
  private pageLifecycleGeneration: number = 0;
  private pageVisible: boolean = false;
  private titleReceiveSequenceByTabId: Map<string, number> = new Map();
  private mediaProbeSequenceByTabId: Map<string, number> = new Map();
  // Last raw MediaPlaybackState reported per tab. Kept separately from
  // tab.audible so a state that never maps to "audible" is still visible in the
  // logs instead of being collapsed into "no change".
  private mediaProbeStateByTabId: Map<string, number> = new Map();
  // Kernel answer: the page is producing sound right now.
  private mediaKernelPlayingByTabId: Map<string, boolean> = new Map();
  // In-page monitor answer: an <audio>/<video> is playing, audible or not. This
  // is the only source that sees a video the page muted itself (autoplay).
  private mediaDomPlayingByTabId: Map<string, boolean> = new Map();
  // One bridge per tab. ArkWeb binds the proxy object when the Web component is
  // created, so the instance must outlive every rebuild of that component.
  private tabMediaBridges: Map<string, TabMediaBridge> = new Map();
  // Injected at document start for every tab. The script is identical for all
  // tabs because the bridge instance, not the page, carries the tab id.
  private mediaMonitorScripts: ScriptItem[] = [
    { script: TAB_MEDIA_MONITOR_SCRIPT, scriptRules: ['*'] },
  ];
  // The mobile implementation uses a native AudioCapturer bridge because
  // ArkWeb's audio capture path can return an authorized but silent stream.
  private micGumScripts: ScriptItem[] = [
    { script: WEB_MIC_GUM_POLYFILL, scriptRules: ['*'] },
  ];
  private lastDefaultZoomPercent: number = 100;
  private settingsListener: (settings: BrowserSettings) => void = (settings: BrowserSettings) => {
    this.applyBrowserSettingsChange(settings);
  };

  @Link route: AppRoute;
  @Link @Watch('handlePendingUrlChanged') pendingUrl: string;
  @Link @Watch('handlePendingNewTabUrlChanged') pendingNewTabUrl: string;
  @Link @Watch('handlePendingNewWindowUrlChanged') pendingNewWindowUrl: string;
  @Link @Watch('handlePendingPrivateWindowUrlChanged') pendingPrivateWindowUrl: string;
  // 清除浏览数据完成信号（SettingsViewModel 在站点数据清理成功后写入时间戳）。
  // 存活的 Web 组件持有内存态，不会自动感知 cookie/站点存储被外部清理，必须
  // 主动硬加载刷新才能不重启应用就生效。
  @StorageLink('browsingDataClearedAt') @Watch('handleBrowsingDataCleared')
  browsingDataClearedAt: number = 0;
  @Link settingsSectionId: string;
  sessionPersistenceEnabled: boolean = true;

  @State viewState: BrowserPageViewState = {
    tabs: [],
    activeTabId: '',
    addressText: '',
    showHome: true,
    currentUrl: 'about:blank',
    canGoBack: false,
    canGoForward: false,
    isPrivate: false,
  };

  // 地址栏当前文本
  @State addressText: string = '';
  // Web 组件当前加载的地址
  @State webSrc: string = 'about:blank';
  // 是否展示首页（新标签页内容），而不是 Web 页面；启动默认展示首页。
  @State showHome: boolean = true;
  @State navCanGoBack: boolean = false;
  @State navCanGoForward: boolean = false;
  // Changes whenever inactive WebView runtimes are evicted so the Web stack
  // unmounts the corresponding native views on the next render pass.
  @State private runtimeMountRevision: number = 0;

  @State showPermissionDialog: boolean = false;
  @State permissionRequest: SitePermissionRequest = EMPTY_PERMISSION_REQUEST;
  @State permissionRememberChoice: boolean = false;
  @State permissionDecisionPending: boolean = false;
  // ArkWeb JavaScript dialogs are application-owned. Keep one pending result
  // per BrowserPage and bind it to the originating tab/runtime so a late
  // callback cannot resolve a dialog belonging to another tab.
  @State showJavaScriptDialog: boolean = false;
  @State javaScriptDialogKind: JavaScriptDialogKind = 'alert';
  @State javaScriptDialogMessage: string = '';
  @State javaScriptDialogDefaultValue: string = '';
  @State javaScriptDialogInputValue: string = '';
  @State javaScriptDialogUrl: string = '';
  private pendingJavaScriptDialog: PendingJavaScriptDialog | null = null;
  @State isAddressEditing: boolean = false;
  @State currentPageBookmarked: boolean = false;
  @State addressSuggestions: AddressSuggestion[] = [];
  @State activeAddressSuggestionIndex: number = -1;
  @State showAddressSuggestions: boolean = false;
  @State downloadIndicator: DownloadIndicatorSnapshot = createIdleDownloadIndicatorSnapshot();
  @State showMainMenu: boolean = false;
  @State mainMenuActiveItemId: string = '';
  @State mainMenuWidth: number = 328;
  @State pageZoomPercent: number = 100;
  @State showBookmarksSubMenu: boolean = false;
  @State bookmarksSubMenuActiveItemId: string = '';
  @State showUaSubMenu: boolean = false;
  @State uaSubMenuActiveItemId: string = '';
  @State showFindPanel: boolean = false;
  @State findText: string = '';
  @State findMatchCount: number = 0;
  @State findActiveIndex: number = 0;
  @State findCaseSensitive: boolean = false;
  @State findIsCounting: boolean = false;
  @State viewportWidth: number = 1280;
  @State viewportHeight: number = 800;
  @State bookmarksSubMenuOffsetX: number = 328;
  @State bookmarksSubMenuOffsetY: number = 0;
  @State uaSubMenuOffsetX: number = 328;
  @State uaSubMenuOffsetY: number = 0;
  @State selectedUaMode: UaMode = 'desktop';
  @State uaRenderRevision: number = 0;
  @State appliedWebSettings: AppliedWebSettings = {
    javaScriptAccess: true,
    imageAccess: true,
    onlineImageAccess: true,
    domStorageAccess: true,
    databaseAccess: true,
  };
  @State currentPageScalePercent: number = 100;
  @State titleButtonAreaWidth: number = 0;
  @State showBookmarkBar: boolean = true;
  @State bookmarkBarItems: BookmarkItem[] = [];
  @State runtimeTabFavicons: TabFaviconPresentation[] = [];
  @State browserWebErrors: BrowserWebErrorState[] = [];
  @State addressSelectionRevision: number = 0;
  @State showContextMenu: boolean = false;
  @State contextMenuX: number = 0;
  @State contextMenuY: number = 0;
  @State contextMenuItems: BrowserContextMenuItem[] = [];
  @State showTabContextMenu: boolean = false;
  @State tabContextMenuX: number = 0;
  @State tabContextMenuY: number = 0;
  @State tabContextMenuItems: BrowserContextMenuItem[] = [];
  @State tabContextTargetId: string = '';
  @State showBookmarkContextMenu: boolean = false;
  @State bookmarkContextMenuX: number = 0;
  @State bookmarkContextMenuY: number = 0;
  @State bookmarkContextMenuItems: BrowserContextMenuItem[] = [];
  @State bookmarkContextTargetId: string = '';
  @State bookmarkFolderMenuX: number = 0;
  @State bookmarkFolderMenuY: number = 0;
  @State bookmarkFolderMenuItems: BrowserContextMenuItem[] = [];
  @State bookmarkFolderMenuTargetId: string = '';
  @State bookmarkFolderMenuTitle: string = '';
  // 文件夹菜单里正在拖拽的书签。普通字段而非 @State：drag 开始瞬间写 @State 会
  // 触发整页重渲染，可能打断刚起步的 drag 会话；BookmarkBar 在 drop 时经回调解析。
  private bookmarkFolderMenuDraggingItem: BookmarkItem | null = null;
  @State showBookmarkRenameDialog: boolean = false;
  @State bookmarkRenameId: string = '';
  @State bookmarkRenameTitle: string = '';
  @State showBookmarkDeleteDialog: boolean = false;
  @State bookmarkDeleteId: string = '';
  @State bookmarkDeleteTitle: string = '';
  @State showBookmarkEditDialog: boolean = false;
  @State bookmarkEditDialogTitle: string = '已添加书签';
  @State bookmarkEditNodeId: string = '';
  @State bookmarkEditName: string = '';
  @State bookmarkEditFolderId: string = BookmarkManager.ROOT_FOLDER_ID;
  @State bookmarkEditFolderIndex: number = 0;
  @State bookmarkEditFolderOptions: BookmarkEditFolderOption[] = [];
  @State bookmarkEditAnchorX: number = 0;
  @State bookmarkEditAnchorY: number = 0;
  @State webContentWidth: number = 1280;
  @State webContentHeight: number = 600;
  @State isFullScreen: boolean = false;
  @State showTabSearch: boolean = false;
  @State tabSearchQuery: string = '';
  @State tabSearchActiveIndex: number = 0;

  private pendingContextMenu: ContextMenuCommandState | null = null;
  private contextMenuTriggerX: number = 0;
  private contextMenuTriggerY: number = 0;
  private webPointerPositionByTabId: Map<string, WebPointerPosition> = new Map();
  // Tabs created through a page's window.open/target=_blank request. This
  // lets window.close() close only script-created tabs, never ordinary tabs.
  private webOpenedTabIds: Set<string> = new Set();
  private pendingSourceViewerByTabId: Map<string, PendingSourceViewer> = new Map();
  private lastFindTextByTabId: Map<string, string> = new Map();
  private pendingFindNavigationDirection: number = 0;

  private readonly mainMenuItems: BrowserMenuItem[] = [
    {
      id: 'new_tab',
      label: '打开新的标签页',
      leadingIconResource: $r('app.media.settings_menu_new_tab'),
      shortcut: 'Ctrl+T'
    },
    {
      id: 'new_window',
      label: '打开新窗口',
      leadingIconResource: $r('app.media.settings_menu_new_window'),
      shortcut: 'Ctrl+N'
    },
    // 暂时预留，后期完善：无痕模式当前不对用户开放，因此不加入主菜单。
    {
      id: 'bookmarks',
      label: '书签',
      leadingIconResource: $r('app.media.settings_menu_bookmarks'),
      showArrow: true,
      shortcut: 'Ctrl+Shift+O'
    },
    {
      id: 'history',
      label: '历史记录',
      leadingIconResource: $r('app.media.settings_menu_history'),
      shortcut: 'Ctrl+H'
    },
    {
      id: 'downloads',
      label: '下载管理',
      leadingIconResource: $r('app.media.settings_menu_downloads'),
      shortcut: 'Ctrl+J'
    },
    // 暂时隐藏：ArkWeb 缩小方向受页面 fit-width 最小比例钳制，待方案完善后再开放。
    // {
    //   id: 'zoom', label: '缩放', leadingIconResource: $r('app.media.settings_menu_zoom'),
    //   kind: 'zoom', dividerBefore: true, zoomPercent: 100
    // },
    {
      id: 'find_in_page',
      label: '页内查找',
      leadingIconResource: $r('app.media.settings_menu_find_in_page'),
      shortcut: 'Ctrl+F',
      dividerBefore: true
    },
    {
      id: 'print',
      label: '打印',
      leadingIconResource: $r('app.media.settings_menu_print'),
      shortcut: 'Ctrl+P'
    },
    {
      id: 'add_to_desktop',
      label: '添加至桌面',
      leadingIconResource: $r('app.media.settings_menu_add_to_desktop'),
      disabled: true
    },
    {
      id: 'save_page_as',
      label: '网页另存为',
      leadingIconResource: $r('app.media.settings_menu_save_page_as'),
      shortcut: 'Ctrl+S'
    },
    // Keep the UA switch available from the browser menu. The submenu and
    // runtime application logic remain shared for every open tab.
    { id: 'ua', label: '浏览器UA标识', leadingIcon: 'A', showArrow: true },
    {
      id: 'settings',
      label: '设置',
      leadingIconResource: $r('app.media.settings_menu_settings'),
      dividerBefore: true
    },
  ];

  private readonly bookmarksSubMenuItems: BrowserMenuItem[] = [
    { id: 'bookmarks_manager', label: '书签管理器' },
    { id: 'toggle_page_bookmark', label: '收藏当前页面' },
    { id: 'show_bookmark_bar', label: '显示书签栏', checked: true },
  ];

  private readonly uaSubMenuItems: BrowserMenuItem[] = [
    { id: 'desktop', label: '桌面版 UA' },
    { id: 'mobile', label: '手机版 UA' },
  ];

  private getResolvedMainMenuItems(): BrowserMenuItem[] { throw new Error('Pending patch implementation'); }

  private getResolvedBookmarksSubMenuItems(): BrowserMenuItem[] { throw new Error('Pending patch implementation'); }

  private getBookmarksSubMenuState(): BrowserSubMenuState { throw new Error('Pending patch implementation'); }

  private getResolvedUaSubMenuItems(): BrowserMenuItem[] { throw new Error('Pending patch implementation'); }

  private getUaSubMenuState(): BrowserSubMenuState { throw new Error('Pending patch implementation'); }

  private getActiveMainMenuSubMenuState(): BrowserSubMenuState { throw new Error('Pending patch implementation'); }

  private shouldCloseTransientOverlays(): boolean { throw new Error('Pending patch implementation'); }

  private closeTransientOverlays(): void { throw new Error('Pending patch implementation'); }

  private navigateToRoute(nextRoute: AppRoute): void { throw new Error('Pending patch implementation'); }

  private normalizeEmbeddedSettingsRoute(): void { throw new Error('Pending patch implementation'); }

  /** 设置相关页面覆盖内容区时，顶部壳始终保留标签栏、地址栏和书签栏。 */
  private isSettingsRouteActive(): boolean { throw new Error('Pending patch implementation'); }

  private getSettingsSectionForRoute(): string { throw new Error('Pending patch implementation'); }

  /**
   * 顶部壳发起的导航会改变内容区，设置页必须先让出内容区，
   * 否则用户按了返回/刷新/地址栏跳转却看不到任何结果。
   */
  private exitSettingsOverlayForNavigation(): void { throw new Error('Pending patch implementation'); }

  /** Opens the single bookmarks manager hosted by the Settings shell. */
  private openBookmarksManager(): void { throw new Error('Pending patch implementation'); }

  /** Opens the unified downloads list hosted by the Settings shell. */
  private openDownloadsManager(): void { throw new Error('Pending patch implementation'); }

  /** Opens the history list hosted by the Settings shell. */
  private openHistoryManager(): void { throw new Error('Pending patch implementation'); }

  private updateMainMenuLayout(width: number, height: number): void { throw new Error('Pending patch implementation'); }

  private getMainMenuRightInset(): number { throw new Error('Pending patch implementation'); }

  private getResolvedMainMenuWidth(): number { throw new Error('Pending patch implementation'); }

  private getMainMenuAnchorX(): number { throw new Error('Pending patch implementation'); }

  private getMainMenuAnchorY(): number { throw new Error('Pending patch implementation'); }

  private getFindPanelAnchorX(): number { throw new Error('Pending patch implementation'); }

  private getFindPanelAnchorY(): number { throw new Error('Pending patch implementation'); }

  private getFindPanelWidth(): number { throw new Error('Pending patch implementation'); }

  private getAddressSuggestionMaxHeight(): number { throw new Error('Pending patch implementation'); }

  private getPermissionDialogWidth(): number { throw new Error('Pending patch implementation'); }

  private getMainMenuMaxHeight(): number { throw new Error('Pending patch implementation'); }

  private getSubMenuMaxHeight(): number { throw new Error('Pending patch implementation'); }

  private getSubMenuOffsetX(subMenuWidth: number): number { throw new Error('Pending patch implementation'); }

  private updateBookmarksSubMenuAnchor(): void { throw new Error('Pending patch implementation'); }

  private updateUaSubMenuAnchor(): void { throw new Error('Pending patch implementation'); }

  private getMainMenuItemOffsetY(itemId: string): number { throw new Error('Pending patch implementation'); }

  // 拖拽重排/移入期间同步抑制 notify 引发的文件夹菜单关闭（notify 是同步回调）。
  private suppressBookmarkFolderMenuClose: boolean = false;

  private bookmarkListener: (_: BookmarkItem[]) => void = (_: BookmarkItem[]) => {
    this.refreshBookmarkBarItems();
    this.syncCurrentBookmarkState(this.viewState.currentUrl);
    if (this.isAddressEditing && this.addressText.trim().length > 0) {
      this.refreshAddressSuggestions(this.addressText);
    }
    this.closeBookmarkContextMenu();
    if (!this.suppressBookmarkFolderMenuClose) {
      this.closeBookmarkFolderMenu();
    }
    // A mutation may invalidate the item currently being edited/deleted (for
    // example, another window removes it). Close transient dialogs as well so
    // a late confirmation cannot act on a stale bookmark id.
    if (this.showBookmarkRenameDialog) {
      this.cancelBookmarkRename();
    }
    if (this.showBookmarkDeleteDialog) {
      this.cancelBookmarkDelete();
    }
  }

  private refreshBookmarkBarItems(): void { throw new Error('Pending patch implementation'); }

  private getBookmarkBarContextMenuItems(bookmark: BookmarkItem | null): BrowserContextMenuItem[] { throw new Error('Pending patch implementation'); }

  private getBookmarkFolderChildren(folderId: string): BookmarkItem[] { throw new Error('Pending patch implementation'); }

  private resolveBookmarkMenuPosition(rawX: number, rawY: number, itemCount: number): ContextMenuPosition { throw new Error('Pending patch implementation'); }

  private showBookmarkBarContextMenu(bookmark: BookmarkItem | null, rawX: number, rawY: number): void { throw new Error('Pending patch implementation'); }

  private getBookmarkMenuIcon(item: BookmarkItem): ResourceStr { throw new Error('Pending patch implementation'); }

  private buildBookmarkFolderMenuItems(children: BookmarkItem[]): BrowserContextMenuItem[] { throw new Error('Pending patch implementation'); }

  private showBookmarkFolderMenu(folder: BookmarkItem, rawX: number, rawY: number): void { throw new Error('Pending patch implementation'); }

  private refreshBookmarkFolderMenuItems(): void { throw new Error('Pending patch implementation'); }

  private handleBookmarkFolderDragStart(itemId: string): void { throw new Error('Pending patch implementation'); }

  private handleBookmarkFolderDragEnd(): void { throw new Error('Pending patch implementation'); }

  private handleBookmarkFolderMenuReorder(sourceItemId: string, targetItemId: string): void { throw new Error('Pending patch implementation'); }

  private closeBookmarkContextMenu(): void { throw new Error('Pending patch implementation'); }

  private closeBookmarkFolderMenu(): void { throw new Error('Pending patch implementation'); }

  private handleBookmarkFolderMenuSelect(item: BrowserContextMenuItem): void { throw new Error('Pending patch implementation'); }

  private handleBookmarkBarDrop(source: BookmarkItem, target: BookmarkItem | null, targetIndex: number): void { throw new Error('Pending patch implementation'); }

  private flushBookmarkMutation(action: string, nodeId: string): void { throw new Error('Pending patch implementation'); }

  private handleBookmarkContextMenuSelect(item: BrowserContextMenuItem): void { throw new Error('Pending patch implementation'); }

  private confirmBookmarkRename(): void { throw new Error('Pending patch implementation'); }

  private cancelBookmarkRename(): void { throw new Error('Pending patch implementation'); }

  private cancelBookmarkDelete(): void { throw new Error('Pending patch implementation'); }

  private confirmBookmarkDelete(): void { throw new Error('Pending patch implementation'); }

  private appLifecycleListener: (p: AppLifecyclePayload) => void = (p: AppLifecyclePayload) => {
    if (p.state === 'background') {
      this.persistSession();
    }
  }

  private memoryPressureListener: (p: MemoryPressurePayload) => void = (p: MemoryPressurePayload) => {
    this.handleMemoryPressure(p);
  }

  private handleMemoryPressure(payload: MemoryPressurePayload): void { throw new Error('Pending patch implementation'); }

  private downloadListener: (_: DownloadTask[]) => void = (_: DownloadTask[]) => {
    this.refreshDownloadIndicator();
  }

  private restoreSessionOnStart(): void { throw new Error('Pending patch implementation'); }

  private persistSession(): void { throw new Error('Pending patch implementation'); }

  private handlePendingUrlChanged(): void { throw new Error('Pending patch implementation'); }

  private handlePendingNewTabUrlChanged(): void { throw new Error('Pending patch implementation'); }

  private handlePendingNewWindowUrlChanged(): void { throw new Error('Pending patch implementation'); }

  private handlePendingPrivateWindowUrlChanged(): void { throw new Error('Pending patch implementation'); }

  // 清除浏览数据完成后立即生效：销毁重建全部 Web 运行时。
  // 实测仅清持久层并 loadUrl 刷新不足以让存活页面退出登录——ArkWeb 渲染
  // 进程持有内存 cookie/会话缓存，不随 WebCookieManager 清理失效（原 bug
  // 的“重启应用才退出登录”正是组件销毁重建后才丢弃内存态的表现）。因此
  // 复用 UA 切换 restartWebRuntimesForUaMode 的重建流程：destroyAll 后递增
  // uaRenderRevision，ForEach key 变化强制所有 Web 组件销毁重建，新组件从
  // 已清空的持久层重新读取站点数据。
  private handleBrowsingDataCleared(): void { throw new Error('Pending patch implementation'); }

  private applyStartupBehaviorOnStart(lifecycleGeneration: number = this.pageLifecycleGeneration): void { throw new Error('Pending patch implementation'); }

  private isPageLifecycleCurrent(generation: number = this.pageLifecycleGeneration): boolean { throw new Error('Pending patch implementation'); }

  private invalidatePendingStartupRestore(reason: string): void { throw new Error('Pending patch implementation'); }

  private titleButtonRectListener: (info: WindowTitleButtonRectInfo) => void = (info: WindowTitleButtonRectInfo) => {
    this.titleButtonAreaWidth = info.width > 0 ? info.width : 0;
    if (this.showBookmarksSubMenu) {
      this.updateBookmarksSubMenuAnchor();
    }
    if (this.showUaSubMenu) {
      this.updateUaSubMenuAnchor();
    }
  }

  private refreshDownloadIndicator(): void { throw new Error('Pending patch implementation'); }

  private getTabStripBackgroundColor(): string { throw new Error('Pending patch implementation'); }

  private getToolbarBackgroundColor(): string { throw new Error('Pending patch implementation'); }

  private getToolbarBorderColor(): string { throw new Error('Pending patch implementation'); }

  private getBookmarkBarBackgroundColor(): string { throw new Error('Pending patch implementation'); }

  private getPageBackgroundColor(): string { throw new Error('Pending patch implementation'); }

  private countPrivateTabs(tabs: Tab[]): number { throw new Error('Pending patch implementation'); }

  private syncPrivateSessionOwner(privateTabCount: number): void { throw new Error('Pending patch implementation'); }

  private releasePrivateSessionOwner(): void { throw new Error('Pending patch implementation'); }

  private applyBrowserSettingsChange(settings: BrowserSettings, forceApplyPageDefaults: boolean = false): void { throw new Error('Pending patch implementation'); }

  private applyCookieSettings(): void { throw new Error('Pending patch implementation'); }

  private permissionPromptListener: (
    request: SitePermissionRequest | null
  ) => void = (request: SitePermissionRequest | null) => {
    if (!request) {
      this.showPermissionDialog = false;
      this.permissionRequest = EMPTY_PERMISSION_REQUEST;
      this.permissionRememberChoice = false;
      this.permissionDecisionPending = false;
      return;
    }

    this.permissionRequest = request;
    this.permissionRememberChoice = request.rememberChoiceDefault;
    this.permissionDecisionPending = false;
    this.closeMainMenu();
    if (this.showFindPanel) {
      this.closeFindPanel();
    }
    if (this.showAddressSuggestions || this.isAddressEditing) {
      this.cancelAddressEditing();
    }
    this.showPermissionDialog = true;
    this.tracePermission('BROWSER_PERMISSION_PROMPT_SHOWN',
      `requestId=${request.requestId} type=${request.permissionType} origin=${request.origin} prompt=custom`);
  }

  aboutToAppear(): void { throw new Error('Pending patch implementation'); }

  aboutToDisappear(): void { throw new Error('Pending patch implementation'); }

  // 首页搜索框提交时导航
  private navigateFromHome(text: string): void { throw new Error('Pending patch implementation'); }

  private goBack(): void { throw new Error('Pending patch implementation'); }

  private goForward(): void { throw new Error('Pending patch implementation'); }

  private beginNativeNavigationCommand(tabId: TabId, direction: PendingNativeNavigation): number { throw new Error('Pending patch implementation'); }

  private clearNativeNavigationCommand(
    tabId: TabId,
    direction: PendingNativeNavigation,
    token: number,
    timedOut: boolean,
  ): boolean { throw new Error('Pending patch implementation'); }

  private cancelPendingNativeNavigation(tabId: TabId, reason: string): boolean { throw new Error('Pending patch implementation'); }

  private handleNativeNavigationTimeout(
    tabId: TabId,
    direction: PendingNativeNavigation,
    token: number,
  ): void { throw new Error('Pending patch implementation'); }

  private reconcileNativeNavigationWithoutCallbacks(
    tabId: TabId,
    runtime: WebRuntime,
    url: string,
    direction: PendingNativeNavigation,
  ): void { throw new Error('Pending patch implementation'); }

  private fallbackToModelNavigation(tabId: TabId, direction: PendingNativeNavigation): void { throw new Error('Pending patch implementation'); }

  private readControllerNavigationState(controller: webview.WebviewController): ControllerNavigationState { throw new Error('Pending patch implementation'); }

  private isNavigationSnapshotCurrent(tabId: TabId | null, state: ControllerNavigationState | null): boolean { throw new Error('Pending patch implementation'); }

  private syncTabNavigationStateFromController(tabId: TabId): void { throw new Error('Pending patch implementation'); }

  private scheduleActiveNavigationStateRefresh(): void { throw new Error('Pending patch implementation'); }

  private reload(ignoreCache: boolean = false): void { throw new Error('Pending patch implementation'); }

  private goHome(): void { throw new Error('Pending patch implementation'); }

  private handleNewTab(): void { throw new Error('Pending patch implementation'); }

  // 暂时预留，后期完善：无痕标签页底层实现保留，暂不提供用户入口。
  private handleNewPrivateTab(): void { throw new Error('Pending patch implementation'); }

  // 暂时预留，后期完善：无痕窗口底层实现保留，暂不提供用户入口。
  private handleNewPrivateWindow(): void { throw new Error('Pending patch implementation'); }

  private handleNewWindow(): void { throw new Error('Pending patch implementation'); }

  private handleTabSelect(tabId: TabId): void { throw new Error('Pending patch implementation'); }

  private handleTabClose(tabId: TabId): void { throw new Error('Pending patch implementation'); }

  private handleCloseTabSet(tabIds: TabId[], reason: string): void { throw new Error('Pending patch implementation'); }

  private getTabContextTarget(): Tab | null { throw new Error('Pending patch implementation'); }

  private buildTabContextMenuItems(tab: Tab): BrowserContextMenuItem[] { throw new Error('Pending patch implementation'); }

  private getTabContextMenuHeight(): number { throw new Error('Pending patch implementation'); }

  private resolveTabContextMenuPosition(position: TabContextMenuPosition): ContextMenuPosition { throw new Error('Pending patch implementation'); }

  private handleTabContextMenu(tabId: TabId, index: number, position: TabContextMenuPosition): void { throw new Error('Pending patch implementation'); }

  private closeTabContextMenu(): void { throw new Error('Pending patch implementation'); }

  private handleTabContextMenuSelect(item: BrowserContextMenuItem): void { throw new Error('Pending patch implementation'); }

  private handleTabMuteIconClick(tabId: TabId): void { throw new Error('Pending patch implementation'); }

  private handleTabMuteToggle(tab: Tab): void { throw new Error('Pending patch implementation'); }

  private reapplyTabMuteToRuntime(tabId: TabId, runtime: WebRuntime): void { throw new Error('Pending patch implementation'); }

  private ensureTabMediaBridge(tabId: TabId): TabMediaBridge { throw new Error('Pending patch implementation'); }

  private releaseTabMediaBridge(tabId: TabId): void { throw new Error('Pending patch implementation'); }

  private handleTabMediaPlayingChanged(tabId: TabId, playing: boolean): void { throw new Error('Pending patch implementation'); }

  private invalidateTabDomMediaState(tabId: TabId): void { throw new Error('Pending patch implementation'); }

  private applyTabAudibleState(tabId: TabId): void { throw new Error('Pending patch implementation'); }

  private handleTabAudioStateChanged(tabId: TabId, event: OnAudioStateChangedEvent): void { throw new Error('Pending patch implementation'); }

  private syncTabMediaState(tabId: TabId, runtime: WebRuntime): void { throw new Error('Pending patch implementation'); }

  private scheduleTabMediaProbe(tabId: TabId, runtime: WebRuntime): void { throw new Error('Pending patch implementation'); }

  private handleRestoreClosedTab(): void { throw new Error('Pending patch implementation'); }

  private handleAddressDraftChange(value: string): void { throw new Error('Pending patch implementation'); }

  private handleAddressSubmit(value: string): void { throw new Error('Pending patch implementation'); }

  private handleAddressSuggestionSelect(suggestion: AddressSuggestion): void { throw new Error('Pending patch implementation'); }

  private handleBack(): void { throw new Error('Pending patch implementation'); }

  private handleForward(): void { throw new Error('Pending patch implementation'); }

  private handleReload(): void { throw new Error('Pending patch implementation'); }

  private handleHome(): void { throw new Error('Pending patch implementation'); }

  private startAddressEditing(): void { throw new Error('Pending patch implementation'); }

  private focusAddressBar(): void { throw new Error('Pending patch implementation'); }

  // 启动后若落在空白新标签页/主页，地址栏自动进入编辑态（与手动新建标签页行为一致）。
  // 焦点落地仍由 AddressBar 的 editing watch → 延迟 requestFocus 兜底，此处只负责切入编辑态。
  private focusAddressBarAfterStartup(state: BrowserPageViewState): void { throw new Error('Pending patch implementation'); }

  private completeAddressEditing(): void { throw new Error('Pending patch implementation'); }

  private cancelAddressEditing(): void { throw new Error('Pending patch implementation'); }

  private getAddressDisplayText(): string { throw new Error('Pending patch implementation'); }

  private simplifyAddressForDisplay(url: string): string { throw new Error('Pending patch implementation'); }

  private canToggleCurrentPageBookmark(): boolean { throw new Error('Pending patch implementation'); }

  private getCurrentBookmarkableUrl(): string { throw new Error('Pending patch implementation'); }

  private resolveCurrentPageFaviconUrl(): string | undefined { throw new Error('Pending patch implementation'); }

  private handleToggleCurrentPageBookmark(): void { throw new Error('Pending patch implementation'); }

  private resolveCurrentPageTitle(): string { throw new Error('Pending patch implementation'); }

  private syncCurrentBookmarkState(url: string): void { throw new Error('Pending patch implementation'); }

  /**
   * Star button entry. Chrome semantics: clicking the star when the page is
   * not bookmarked adds it immediately and opens the "已添加书签" dialog;
   * when already bookmarked it opens the same dialog as "修改书签".
   */
  private openBookmarkEditDialogForCurrentPage(): void { throw new Error('Pending patch implementation'); }

  /**
   * Anchor the popover right under the address-bar star. Coordinates come
   * from the star's onAreaChange (window vp, same unit and frame as
   * position()), and the web-area Stack spans the whole window, so window
   * coordinates apply directly. Falls back below the toolbar.
   */
  private updateBookmarkEditDialogAnchor(): void { throw new Error('Pending patch implementation'); }

  private getBookmarkEditDialogWidth(): number { throw new Error('Pending patch implementation'); }

  private buildBookmarkEditFolderOptions(): BookmarkEditFolderOption[] { throw new Error('Pending patch implementation'); }

  private confirmBookmarkEditDialog(): void { throw new Error('Pending patch implementation'); }

  private removeBookmarkFromEditDialog(): void { throw new Error('Pending patch implementation'); }

  private closeBookmarkEditDialog(): void { throw new Error('Pending patch implementation'); }

  private clearAddressSuggestions(): void { throw new Error('Pending patch implementation'); }

  private hasAddressSuggestions(): boolean { throw new Error('Pending patch implementation'); }

  private getHighlightedAddressSuggestion(): AddressSuggestion | null { throw new Error('Pending patch implementation'); }

  private getSelectedAddressSuggestionId(): string { throw new Error('Pending patch implementation'); }

  private moveAddressSuggestionSelection(step: number): void { throw new Error('Pending patch implementation'); }

  private handleAddressSuggestionKeyEvent(event: KeyEvent): boolean { throw new Error('Pending patch implementation'); }

  private isShiftPressed(event: KeyEvent): boolean { throw new Error('Pending patch implementation'); }

  private refreshAddressSuggestions(value: string): void { throw new Error('Pending patch implementation'); }

  private recordTabPageHistory(tabId: TabId, url: string, title?: string): void { throw new Error('Pending patch implementation'); }

  private isHttpUrl(url: string): boolean { throw new Error('Pending patch implementation'); }

  private isAboutBlankUrl(url: string): boolean { throw new Error('Pending patch implementation'); }

  private findTab(tabId: TabId): Tab | null { throw new Error('Pending patch implementation'); }

  private handleKeyEvent(event: KeyEvent): boolean { throw new Error('Pending patch implementation'); }

  private handleFindPanelKeyEvent(event: KeyEvent): boolean { throw new Error('Pending patch implementation'); }

  private handleMainMenuKeyEvent(event: KeyEvent): boolean { throw new Error('Pending patch implementation'); }

  private getEnabledMainMenuItems(): BrowserMenuItem[] { throw new Error('Pending patch implementation'); }

  private getDefaultMainMenuItemId(): string { throw new Error('Pending patch implementation'); }

  private getActiveMainMenuItem(): BrowserMenuItem | null { throw new Error('Pending patch implementation'); }

  private moveMainMenuHighlight(step: number): void { throw new Error('Pending patch implementation'); }

  private syncMainMenuSubMenuForActiveItem(): void { throw new Error('Pending patch implementation'); }

  private openMainMenu(): void { throw new Error('Pending patch implementation'); }

  private closeMainMenu(): void { throw new Error('Pending patch implementation'); }

  private updateMainMenuHover(item: BrowserMenuItem): void { throw new Error('Pending patch implementation'); }

  private handleMainMenuSelect(item: BrowserMenuItem): void { throw new Error('Pending patch implementation'); }

  private getEnabledBookmarksSubMenuItems(): BrowserMenuItem[] { throw new Error('Pending patch implementation'); }

  private getActiveBookmarksSubMenuItem(): BrowserMenuItem | null { throw new Error('Pending patch implementation'); }

  private openBookmarksSubMenu(): void { throw new Error('Pending patch implementation'); }

  private closeBookmarksSubMenu(): void { throw new Error('Pending patch implementation'); }

  private moveBookmarksSubMenuHighlight(step: number): void { throw new Error('Pending patch implementation'); }

  private updateBookmarksSubMenuHover(item: BrowserMenuItem): void { throw new Error('Pending patch implementation'); }

  private handleBookmarksSubMenuSelect(item: BrowserMenuItem): void { throw new Error('Pending patch implementation'); }

  private toggleBookmarkBar(): void { throw new Error('Pending patch implementation'); }

  private getEnabledUaSubMenuItems(): BrowserMenuItem[] { throw new Error('Pending patch implementation'); }

  private getActiveUaSubMenuItem(): BrowserMenuItem | null { throw new Error('Pending patch implementation'); }

  private openUaSubMenu(): void { throw new Error('Pending patch implementation'); }

  private closeUaSubMenu(): void { throw new Error('Pending patch implementation'); }

  private moveUaSubMenuHighlight(step: number): void { throw new Error('Pending patch implementation'); }

  private updateUaSubMenuHover(item: BrowserMenuItem): void { throw new Error('Pending patch implementation'); }

  private handleUaSubMenuSelect(item: BrowserMenuItem): void { throw new Error('Pending patch implementation'); }

  private restartWebRuntimesForUaMode(): void { throw new Error('Pending patch implementation'); }

  private applyUserAgentToAllRuntimes(): number { throw new Error('Pending patch implementation'); }

  private reapplyPageRuntimeVisualState(): void { throw new Error('Pending patch implementation'); }

  private applyPageZoom(): void { throw new Error('Pending patch implementation'); }

  private adjustPageZoom(step: number): void { throw new Error('Pending patch implementation'); }

  private resetPageZoom(): void { throw new Error('Pending patch implementation'); }

  private clampPageZoomPercent(scale: number): number { throw new Error('Pending patch implementation'); }

  private normalizePageScalePercent(scale: number): number { throw new Error('Pending patch implementation'); }

  private resolveCurrentPageFactor(): number { throw new Error('Pending patch implementation'); }

  private resolveTargetZoomPercent(): number { throw new Error('Pending patch implementation'); }

  private openFindPanel(): void { throw new Error('Pending patch implementation'); }

  private closeFindPanel(): void { throw new Error('Pending patch implementation'); }

  private updateFindText(value: string): void { throw new Error('Pending patch implementation'); }

  private applyPageFindHighlights(): void { throw new Error('Pending patch implementation'); }

  private countFindMatches(keyword: string): number { throw new Error('Pending patch implementation'); }

  private focusPageFindResult(nextIndex: number, forward: boolean): void { throw new Error('Pending patch implementation'); }

  private focusNextFindResult(): void { throw new Error('Pending patch implementation'); }

  private focusPrevFindResult(): void { throw new Error('Pending patch implementation'); }

  private openFindDirection(forward: boolean): void { throw new Error('Pending patch implementation'); }

  private getFilteredTabSearchTabs(): Tab[] { throw new Error('Pending patch implementation'); }

  private openTabSearch(): void { throw new Error('Pending patch implementation'); }

  private closeTabSearch(): void { throw new Error('Pending patch implementation'); }

  private updateTabSearchQuery(value: string): void { throw new Error('Pending patch implementation'); }

  private moveTabSearchHighlight(step: number): void { throw new Error('Pending patch implementation'); }

  private selectTabSearchResult(tab: Tab): void { throw new Error('Pending patch implementation'); }

  private selectActiveTabSearchResult(): void { throw new Error('Pending patch implementation'); }

  private handleTabSearchKeyEvent(event: KeyEvent): boolean { throw new Error('Pending patch implementation'); }

  private getTabSearchWidth(): number { throw new Error('Pending patch implementation'); }

  @Builder
  private TabSearchPanel() {
    Column() {}
  }

  private handleFindSearchResult(tabId: TabId, runtime: WebRuntime, event: OnSearchResultReceiveEvent): void { throw new Error('Pending patch implementation'); }

  private getFindCountText(): string { throw new Error('Pending patch implementation'); }

  private updateFindCaseSensitive(value: boolean): void { throw new Error('Pending patch implementation'); }

  private clearPageFindHighlights(): void { throw new Error('Pending patch implementation'); }

  @Builder
  private FindPanel() {
    Column() {}
  }

  private showOperationToast(message: string): void { throw new Error('Pending patch implementation'); }

  private stopActiveLoading(): void { throw new Error('Pending patch implementation'); }

  private toggleFullScreen(): void { throw new Error('Pending patch implementation'); }

  private openClearBrowsingData(): void { throw new Error('Pending patch implementation'); }

  private getActivePageTitle(fallback: string): string { throw new Error('Pending patch implementation'); }

  private sanitizeFileName(value: string, fallback: string): string { throw new Error('Pending patch implementation'); }

  private printCurrentPage(): void { throw new Error('Pending patch implementation'); }

  private saveCurrentPage(): void { throw new Error('Pending patch implementation'); }

  private async choosePageArchiveDestination(
    context: common.UIAbilityContext,
    archivePath: string,
    fileName: string,
  ): Promise<void> { throw new Error('Pending patch implementation'); }

  private viewCurrentPageSource(): void { throw new Error('Pending patch implementation'); }

  private buildSourceViewerDocument(pageUrl: string, source: string): string { throw new Error('Pending patch implementation'); }

  private openLocalFile(): void { throw new Error('Pending patch implementation'); }

  private applyShortcutAction(action: BrowserShortcutAction): void { throw new Error('Pending patch implementation'); }

  private applyViewState(
    state: BrowserPageViewState,
    loadWeb: boolean,
    refreshNavigationState: boolean = true,
    persistSession: boolean = true,
  ): void { throw new Error('Pending patch implementation'); }

  private loadTabUrl(tabId: TabId, url: string, force: boolean = false): void { throw new Error('Pending patch implementation'); }

  private performTabUrlLoad(tabId: TabId, url: string, reuseCurrentRequest: boolean): void { throw new Error('Pending patch implementation'); }

  private flushPendingTabLoad(tabId: TabId): void { throw new Error('Pending patch implementation'); }

  private handleTabControllerAttached(tabId: TabId, runtime: WebRuntime): void { throw new Error('Pending patch implementation'); }

  private attachTabDownloadDelegate(tabId: TabId, runtime: WebRuntime): void { throw new Error('Pending patch implementation'); }

  private async handleArkWebDownload(tabId: TabId, runtime: WebRuntime,
    item: webview.WebDownloadItem): Promise<void> { throw new Error('Pending patch implementation'); }

  private handleTabWebDisappear(tabId: TabId, runtime: WebRuntime): void { throw new Error('Pending patch implementation'); }

  private shouldSkipTabUrlLoad(tabId: TabId, url: string): boolean { throw new Error('Pending patch implementation'); }

  private markTabControllerAttached(tabId: TabId): void { throw new Error('Pending patch implementation'); }

  private markTabLoadRequested(tabId: TabId, url: string): void { throw new Error('Pending patch implementation'); }

  private markTabLoadCommitted(tabId: TabId, url: string): void { throw new Error('Pending patch implementation'); }

  private markTabLoadCompleted(tabId: TabId, url: string): void { throw new Error('Pending patch implementation'); }

  private markTabLoadFailed(tabId: TabId, url: string): void { throw new Error('Pending patch implementation'); }

  private beginTabControllerNavigation(tabId: TabId, expectedUrl: string = ''): void { throw new Error('Pending patch implementation'); }

  private enterTabHome(tabId: TabId): void { throw new Error('Pending patch implementation'); }

  private clearRequestedUrlsForAllTabs(): void { throw new Error('Pending patch implementation'); }

  private clearTabWebRuntimeState(tabId: TabId): void { throw new Error('Pending patch implementation'); }

  private currentRuntimeRevision(tabId: TabId): number { throw new Error('Pending patch implementation'); }

  /**
   * Adopt the currently bound WebView runtime and invalidate state left by a
   * destroyed/recreated controller. Old callbacks are still rejected by the
   * object identity check, while the revision is also logged and checked by
   * delayed work such as title/favicon capture.
   */
  private syncTabRuntimeRevision(tabId: TabId, runtime?: WebRuntime): TabWebRuntimeState { throw new Error('Pending patch implementation'); }

  private getTabNavigationRevision(tabId: TabId): number { throw new Error('Pending patch implementation'); }

  private isCurrentTabNavigation(tabId: TabId, runtime: WebRuntime, navigationRevision: number,
    url: string = ''): boolean { throw new Error('Pending patch implementation'); }

  private beginTabNavigationRevision(tabId: TabId, expectedUrl: string = ''): number { throw new Error('Pending patch implementation'); }

  private adoptTabNavigationRevision(tabId: TabId, url: string): number { throw new Error('Pending patch implementation'); }

  private getTabWebRuntimeState(tabId: TabId): TabWebRuntimeState { throw new Error('Pending patch implementation'); }

  private ensureActiveRuntime(): WebRuntime | null { throw new Error('Pending patch implementation'); }

  private ensureRuntimeForTab(tabId: TabId): WebRuntime { throw new Error('Pending patch implementation'); }

  private getRuntimeProtectionIds(preferredTabId?: TabId): string[] { throw new Error('Pending patch implementation'); }

  private updateWebContentLayout(width: number, height: number): void { throw new Error('Pending patch implementation'); }

  private readContextMenuString(reader: () => string): string { throw new Error('Pending patch implementation'); }

  private readContextMenuBoolean(reader: () => boolean): boolean { throw new Error('Pending patch implementation'); }

  private readContextMenuNumber(reader: () => number): number { throw new Error('Pending patch implementation'); }

  private buildContextMenuItems(
    tabId: TabId,
    param: WebContextMenuParam,
  ): ContextMenuResolution { throw new Error('Pending patch implementation'); }

  private repositionContextMenu(): void { throw new Error('Pending patch implementation'); }

  private resolveContextMenuPosition(rawX: number, rawY: number, itemCount: number): ContextMenuPosition { throw new Error('Pending patch implementation'); }

  private getContextMenuWidth(): number { throw new Error('Pending patch implementation'); }

  private getContextMenuMaxHeight(): number { throw new Error('Pending patch implementation'); }

  private clearContextMenuState(): void { throw new Error('Pending patch implementation'); }

  private closeContextMenu(closeKernel: boolean = true): void { throw new Error('Pending patch implementation'); }

  private executeContextMenuResult(operation: (result: WebContextMenuResult) => void): void { throw new Error('Pending patch implementation'); }

  private executeContextMenuPaste(): void { throw new Error('Pending patch implementation'); }

  private createTabContextMenuHandler(tabId: TabId): (event: OnContextMenuShowEvent) => boolean { throw new Error('Pending patch implementation'); }

  private createTabContextMenuHideHandler(tabId: TabId): () => void { throw new Error('Pending patch implementation'); }

  private handleTabContextMenuShow(tabId: TabId, runtime: WebRuntime, event: OnContextMenuShowEvent): boolean { throw new Error('Pending patch implementation'); }

  private handleContextMenuDismiss(): void { throw new Error('Pending patch implementation'); }

  private navigateContextLinkInNewTab(url: string): void { throw new Error('Pending patch implementation'); }

  private handleContextMenuSelect(item: BrowserContextMenuItem): void { throw new Error('Pending patch implementation'); }

  private isActiveTabId(tabId: TabId): boolean { throw new Error('Pending patch implementation'); }

  private getControllerForTab(tabId: TabId): webview.WebviewController { throw new Error('Pending patch implementation'); }

  private isCurrentTabRuntime(tabId: TabId, runtime: WebRuntime): boolean { throw new Error('Pending patch implementation'); }

  private createTabScaleChangeHandler(tabId: TabId): (event: OnScaleChangeEvent) => void { throw new Error('Pending patch implementation'); }

  private createTabMouseHandler(tabId: TabId): (event: MouseEvent) => void { throw new Error('Pending patch implementation'); }

  private createTabDownloadHandler(tabId: TabId): (event: OnDownloadStartEvent) => void { throw new Error('Pending patch implementation'); }

  private createTabLoadInterceptHandler(tabId: TabId): (event: OnLoadInterceptEvent) => boolean { throw new Error('Pending patch implementation'); }

  private createTabGeolocationHandler(tabId: TabId): (event: OnGeolocationShowEvent) => void { throw new Error('Pending patch implementation'); }

  private createTabPermissionHandler(tabId: TabId): (event: OnPermissionRequestEvent) => void { throw new Error('Pending patch implementation'); }

  private createTabControllerAttachedHandler(tabId: TabId): () => void { throw new Error('Pending patch implementation'); }

  private createTabDisappearHandler(tabId: TabId): () => void { throw new Error('Pending patch implementation'); }

  private createTabPageBeginHandler(tabId: TabId): (event: OnPageBeginEvent) => void { throw new Error('Pending patch implementation'); }

  private createTabPageEndHandler(tabId: TabId): (event: OnPageEndEvent) => void { throw new Error('Pending patch implementation'); }

  private createTabAudioStateChangedHandler(tabId: TabId): (event: OnAudioStateChangedEvent) => void { throw new Error('Pending patch implementation'); }

  private createTabHistoryUpdateHandler(tabId: TabId): (details: LoadCommittedDetails) => void { throw new Error('Pending patch implementation'); }

  private createTabTitleHandler(tabId: TabId): (event: OnTitleReceiveEvent) => void { throw new Error('Pending patch implementation'); }

  private createTabFaviconHandler(tabId: TabId): (event: OnFaviconReceivedEvent) => void { throw new Error('Pending patch implementation'); }

  private createTabAlertHandler(tabId: TabId): (event: OnAlertEvent) => boolean { throw new Error('Pending patch implementation'); }

  private createTabConfirmHandler(tabId: TabId): (event: OnConfirmEvent) => boolean { throw new Error('Pending patch implementation'); }

  private createTabPromptHandler(tabId: TabId): (event: OnPromptEvent) => boolean { throw new Error('Pending patch implementation'); }

  private createTabBeforeUnloadHandler(tabId: TabId): (event: OnBeforeUnloadEvent) => boolean { throw new Error('Pending patch implementation'); }

  private createTabConsoleHandler(tabId: TabId): (event: OnConsoleEvent) => boolean { throw new Error('Pending patch implementation'); }

  /**
   * Handles window.open()/target=_blank without letting ArkWeb block the
   * renderer. User-triggered non-dialog requests become a real browser tab;
   * dialog-style requests (window.open with width/height features) become a
   * chrome-less popup window whose Web binds to the pending ArkWeb handler.
   * Requests with no user gesture are blocked by default to match
   * popup-blocking UX.
   */
  private createTabWindowNewHandler(tabId: TabId): (event: OnWindowNewEvent) => void { throw new Error('Pending patch implementation'); }

  private handleTabWindowNewRequest(tabId: TabId, event: OnWindowNewEvent): void { throw new Error('Pending patch implementation'); }

  private createTabWindowExitHandler(tabId: TabId): () => void { throw new Error('Pending patch implementation'); }

  private cancelWebWindow(handler: ControllerHandler, reason: string): void { throw new Error('Pending patch implementation'); }

  private getPopupWindowTitle(targetUrl: string): string { throw new Error('Pending patch implementation'); }

  private openJavaScriptDialog(tabId: TabId, runtime: WebRuntime, kind: JavaScriptDialogKind,
    url: string, message: string, defaultValue: string, result: JsResult): boolean { throw new Error('Pending patch implementation'); }

  private resolveJavaScriptDialog(confirmed: boolean): void { throw new Error('Pending patch implementation'); }

  private createTabErrorHandler(tabId: TabId): (event: OnErrorReceiveEvent) => void { throw new Error('Pending patch implementation'); }

  private createTabHttpErrorHandler(tabId: TabId): (event: OnHttpErrorReceiveEvent) => void { throw new Error('Pending patch implementation'); }

  private createTabSslErrorHandler(): (event: OnSslErrorEventReceiveEvent) => void { throw new Error('Pending patch implementation'); }

  private createTabRenderProcessNotRespondingHandler(tabId: TabId): (data: RenderProcessNotRespondingData) => void { throw new Error('Pending patch implementation'); }

  private createTabRenderProcessRespondingHandler(tabId: TabId): () => void { throw new Error('Pending patch implementation'); }

  private createTabRenderExitedHandler(tabId: TabId): (event: OnRenderExitedEvent) => void { throw new Error('Pending patch implementation'); }

  private createTabSearchResultHandler(tabId: TabId): (event: OnSearchResultReceiveEvent) => void { throw new Error('Pending patch implementation'); }

  private handleTabScaleChange(tabId: TabId, runtime: WebRuntime, event: OnScaleChangeEvent): void { throw new Error('Pending patch implementation'); }

  private handleTabPageBegin(tabId: TabId, runtime: WebRuntime, event: OnPageBeginEvent): void { throw new Error('Pending patch implementation'); }

  private handleTabPageEnd(tabId: TabId, runtime: WebRuntime, event: OnPageEndEvent): void { throw new Error('Pending patch implementation'); }

  private handleTabHistoryUpdate(tabId: TabId, runtime: WebRuntime, details: LoadCommittedDetails): void { throw new Error('Pending patch implementation'); }

  private handleTabTitleReceive(tabId: TabId, runtime: WebRuntime, event: OnTitleReceiveEvent): void { throw new Error('Pending patch implementation'); }

  private scheduleTabTitleCapture(tabId: TabId, runtime: WebRuntime, url: string, navigationRevision: number): void { throw new Error('Pending patch implementation'); }

  private captureTabTitle(tabId: TabId, runtime: WebRuntime, url: string, delay: number,
    navigationRevision: number): void { throw new Error('Pending patch implementation'); }

  private handleTabFaviconReceived(tabId: TabId, runtime: WebRuntime, event: OnFaviconReceivedEvent): void { throw new Error('Pending patch implementation'); }

  private captureTabFavicon(tabId: TabId, runtime: WebRuntime, navigationRevision: number): void { throw new Error('Pending patch implementation'); }

  private scheduleTabFaviconCapture(tabId: TabId, runtime: WebRuntime, navigationRevision: number): void { throw new Error('Pending patch implementation'); }

  private persistTabFavicon(
    tabId: TabId,
    runtime: WebRuntime,
    favicon: PixelMap,
    navigationUrl: string,
    authoritative: boolean = true,
    navigationRevision: number = 0,
  ): void { throw new Error('Pending patch implementation'); }

  private hasRuntimeTabFaviconForCurrentTab(tabId: TabId): boolean { throw new Error('Pending patch implementation'); }

  /**
   * onFaviconReceived does not include a URL. The controller URL is normally
   * the best signal, but it can advance before the tab model receives
   * onPageBegin. Accept the callback when it matches any URL belonging to the
   * active navigation generation, and use that URL for async validation.
   */
  private resolveFaviconNavigationUrl(tabId: TabId, runtime: WebRuntime, tabUrl: string): string { throw new Error('Pending patch implementation'); }

  private readControllerUrl(controller: webview.WebviewController): string { throw new Error('Pending patch implementation'); }

  private beginFaviconGeneration(tabId: TabId, expectedUrl: string = ''): void { throw new Error('Pending patch implementation'); }

  private getFaviconGeneration(tabId: TabId): number { throw new Error('Pending patch implementation'); }

  private updateRuntimeTabFavicon(
    tabId: TabId,
    favicon: PixelMap | null,
    navigationUrl: string,
    ownedByApp: boolean = false,
  ): void { throw new Error('Pending patch implementation'); }

  private updateRuntimeTabFaviconDataUri(tabId: TabId, navigationUrl: string, dataUri: string): void { throw new Error('Pending patch implementation'); }

  private handleTabLoadError(tabId: TabId, runtime: WebRuntime, event: OnErrorReceiveEvent): void { throw new Error('Pending patch implementation'); }

  private handleTabHttpError(tabId: TabId, runtime: WebRuntime, event: OnHttpErrorReceiveEvent): void { throw new Error('Pending patch implementation'); }

  private handleTabRenderProcessNotResponding(
    tabId: TabId,
    runtime: WebRuntime,
    data: RenderProcessNotRespondingData,
  ): void { throw new Error('Pending patch implementation'); }

  private handleTabRenderProcessResponding(tabId: TabId, runtime: WebRuntime): void { throw new Error('Pending patch implementation'); }

  private handleTabRenderExited(tabId: TabId, runtime: WebRuntime, event: OnRenderExitedEvent): void { throw new Error('Pending patch implementation'); }

  private readWebResourceErrorInfo(error: WebResourceError): WebResourceErrorInfo { throw new Error('Pending patch implementation'); }

  private getTabErrorUrl(tabId: TabId): string { throw new Error('Pending patch implementation'); }

  private isCurrentMainFrameRequest(tabId: TabId, isMainFrame: boolean, url: string): boolean { throw new Error('Pending patch implementation'); }

  private setTabBrowserWebError(error: BrowserWebErrorState): void { throw new Error('Pending patch implementation'); }

  private clearTabBrowserWebError(tabId: TabId, kind?: BrowserWebErrorKind): void { throw new Error('Pending patch implementation'); }

  private clearRuntimeTabFavicon(tabId: TabId): void { throw new Error('Pending patch implementation'); }

  private releaseOwnedRuntimeFavicons(entries: TabFaviconPresentation[]): void { throw new Error('Pending patch implementation'); }

  private releaseFaviconPixelMap(favicon: PixelMap): void { throw new Error('Pending patch implementation'); }

  private describePixelMap(favicon: PixelMap): string { throw new Error('Pending patch implementation'); }

  private traceFavicon(stage: string, tabId: TabId, url: string = '', detail: string = ''): void { throw new Error('Pending patch implementation'); }

  private tracePermission(stage: string, detail: string): void { throw new Error('Pending patch implementation'); }

  private traceNavigationState(
    stage: string,
    tabId: TabId | null,
    state: ControllerNavigationState | null,
    detail: string = '',
  ): void { throw new Error('Pending patch implementation'); }

  /** Keep navigation diagnostics useful without exposing full paths/query strings. */
  private describeNavigationUrl(url: string): string { throw new Error('Pending patch implementation'); }

  private describeNavigationLifecycle(state: WebNavigationLifecycleState): string { throw new Error('Pending patch implementation'); }

  private hasRuntimeTabFaviconForUrl(tabId: TabId, url: string): boolean { throw new Error('Pending patch implementation'); }

  private hasPendingFaviconForUrl(tabId: TabId, url: string): boolean { throw new Error('Pending patch implementation'); }

  private invalidateTabFavicon(tabId: TabId): void { throw new Error('Pending patch implementation'); }

  private getActiveRuntime(): WebRuntime | null { throw new Error('Pending patch implementation'); }

  private getActiveController(): webview.WebviewController | null { throw new Error('Pending patch implementation'); }

  private shouldRenderTabWeb(tab: Tab): boolean { throw new Error('Pending patch implementation'); }

  private getTabWebWidth(tabId: TabId): Length { throw new Error('Pending patch implementation'); }

  private getTabWebHeight(tabId: TabId): Length { throw new Error('Pending patch implementation'); }

  private getTabWebOpacity(tabId: TabId): number { throw new Error('Pending patch implementation'); }

  private onZoomOutWindow(): void { throw new Error('Pending patch implementation'); }

  private onZoomInWindow(): void { throw new Error('Pending patch implementation'); }

  private onMinimizeWindow(): void { throw new Error('Pending patch implementation'); }

  private onMaximizeWindow(): void { throw new Error('Pending patch implementation'); }

  private onCloseWindow(): void { throw new Error('Pending patch implementation'); }

  private openBookmarkBarItem(bookmark: BookmarkItem): void { throw new Error('Pending patch implementation'); }

  private async handleDownloadStart(tabId: TabId, runtime: WebRuntime,
    event: OnDownloadStartEvent): Promise<void> { throw new Error('Pending patch implementation'); }

  private async startImageDownload(imageUrl: string, tab: Tab): Promise<void> { throw new Error('Pending patch implementation'); }

  private handlePermissionDialogDecision(): void { throw new Error('Pending patch implementation'); }

  private handlePermissionDialogCancel(): void { throw new Error('Pending patch implementation'); }

  private async ensureSystemPermission(permissionType: SitePermissionType): Promise<boolean> { throw new Error('Pending patch implementation'); }

  private async handleGeolocationShow(tabId: TabId, runtime: WebRuntime, event: OnGeolocationShowEvent): Promise<void> { throw new Error('Pending patch implementation'); }

  private async handleProtectedPermissionRequest(
    tabId: TabId,
    runtime: WebRuntime,
    event: OnPermissionRequestEvent
  ): Promise<void> { throw new Error('Pending patch implementation'); }

  @Builder
  private ActionIcon(icon: Resource, onPress: () => void) {
    Column() {}
  }

  @Builder
  private MainMenuTriggerIcon() {
    Column() {}
  }

  @Builder
  private MainMenuOverlay() {
    Column() {}
  }

  @Builder
  private ContextMenuOverlay() {
    Column() {}
  }

  @Builder
  private TabContextMenuOverlay() {
    Column() {}
  }

  @Builder
  private BookmarkBarContextMenuOverlay() {
    Column() {}
  }

  @Builder
  private BookmarkFolderMenuOverlay() {
    Column() {}
  }

  @Builder
  private BookmarkRenameOverlay() {
    Column() {}
  }

  @Builder
  private BookmarkDeleteOverlay() {
    Column() {}
  }

  /**
   * Chrome-style add/edit bookmark popover anchored under the address-bar
   * star. No dim backdrop (click-through catcher is fully transparent) and
   * an outer drop shadow, matching the native context-menu styling. The
   * bookmark is already added when the dialog appears in "已添加书签" mode,
   * so closing the dialog keeps it — only 移除 deletes it.
   */
  @Builder
  private BookmarkEditOverlay() {
    Column() {}
  }

  @Builder
  private JavaScriptDialogOverlay() {
    Column() {}
  }

  build() {
    Column() {}
  }
}
