import { display, window, KeyboardAvoidMode } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { TrackpadClient } from '../common/TrackpadClient';
import { TrackpadEngine } from '../common/TrackpadEngine';

PersistentStorage.persistProp('rm_host', '');
PersistentStorage.persistProp('rm_port', '8765');
PersistentStorage.persistProp('rm_sensitivity', 1.0);
PersistentStorage.persistProp('rm_natural', true);

const STATE_IDLE: number = 0;
const STATE_CONNECTING: number = 1;
const STATE_CONNECTED: number = 2;
const STATE_ERROR: number = 3;

@Entry
@Component
struct Index {
  @StorageLink('rm_host') host: string = '';
  @StorageLink('rm_port') port: string = '8765';
  @StorageLink('rm_sensitivity') sensitivity: number = 1.0;
  @StorageLink('rm_natural') natural: boolean = true;

  @State connState: number = STATE_IDLE;
  @State statusText: string = '未连接电脑';
  @State setupVisible: boolean = true;
  @State dragging: boolean = false;
  @State rippleVisible: boolean = false;
  @State rippleX: number = 0;
  @State rippleY: number = 0;
  @State rippleScale: number = 0.4;
  @State rippleOpacity: number = 0;
  @State keyboardActive: boolean = false;
  @State kbText: string = '';
  @State kbCtrl: boolean = false;
  @State kbShift: boolean = false;
  @State kbAlt: boolean = false;

  private client: TrackpadClient = new TrackpadClient();
  private engine: TrackpadEngine = new TrackpadEngine();
  private rippleTimer: number = -1;
  private mainWindow: window.Window | null = null;
  private lastKbText: string = '';
  private fKeys: string[] = ['f1', 'f2', 'f3', 'f4', 'f5', 'f6', 'f7', 'f8', 'f9', 'f10', 'f11', 'f12'];

  aboutToAppear(): void {
    this.applyEngineConfig();
    try {
      this.engine.pxPerVp = display.getDefaultDisplaySync().densityPixels;
    } catch (err) {
      this.engine.pxPerVp = 3.0;
    }
    // 软键盘弹出时压缩窗口内容而不是整体上移，保证底部按键区完整可见
    try {
      this.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.RESIZE);
    } catch (err) {
      console.warn('setKeyboardAvoidMode failed');
    }

    this.client.onStateChange = (state: string, message: string) => {
      this.handleState(state, message);
    };
    this.engine.onMove = (dx: number, dy: number) => {
      this.client.sendMove(dx, dy);
    };
    this.engine.onScroll = (dx: number, dy: number) => {
      this.client.sendScroll(dx, dy);
    };
    this.engine.onButton = (button: number, down: boolean) => {
      this.client.sendButton(button, down);
      this.dragging = down;
    };
    this.engine.onClick = (button: number) => {
      this.client.sendClick(button);
    };
    this.engine.onTap = (x: number, y: number) => {
      this.showRipple(x, y);
    };

    // 手势数据在触摸事件回调里即时发送，避免定时器量化带来的节奏抖动
    const context = this.getUIContext().getHostContext() as common.Context;
    if (context !== undefined) {
      window.getLastWindow(context).then((win: window.Window) => {
        this.mainWindow = win;
      }).catch((err: BusinessError) => {
        console.error(`getLastWindow failed: ${err.code}`);
      });
    }
  }

  onPageHide(): void {
    // 应用切到后台时释放可能仍处于按下状态的按键
    this.engine.cancel();
  }

  aboutToDisappear(): void {
    if (this.rippleTimer >= 0) {
      clearTimeout(this.rippleTimer);
      this.rippleTimer = -1;
    }
    this.engine.cancel();
    this.client.close(true);
    this.setKeepScreenOn(false);
  }

  build() {
    Column() {
      this.Header()
      if (this.setupVisible) {
        this.Setup()
      }
      this.Pad()
      if (this.keyboardActive) {
        this.KeyboardBar()
      } else {
        this.Footer()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#0A0C10')
  }

  @Builder
  Header() {
    Row() {
      Column({ space: 3 }) {
        Text('Remote Mouse')
          .fontSize(19)
          .fontWeight(FontWeight.Bold)
          .fontColor('#F3F4F6')
        Row({ space: 6 }) {
          Circle()
            .width(7)
            .height(7)
            .fill(this.statusColor())
          Text(this.statusText)
            .fontSize(12)
            .fontColor('#8B93A1')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Button('键盘')
        .fontSize(13)
        .height(32)
        .padding({ left: 14, right: 14 })
        .backgroundColor(this.keyboardActive ? '#2563EB' : '#1A1F2B')
        .fontColor(this.keyboardActive ? '#FFFFFF' : '#D5DAE3')
        .borderRadius(16)
        .margin({ right: 8 })
        .enabled(this.connState === STATE_CONNECTED)
        .opacity(this.connState === STATE_CONNECTED ? 1 : 0.4)
        .onClick(() => {
          this.toggleKeyboard();
        })

      Button(this.setupVisible ? '收起' : '设置')
        .fontSize(13)
        .height(32)
        .padding({ left: 14, right: 14 })
        .backgroundColor('#1A1F2B')
        .fontColor('#D5DAE3')
        .borderRadius(16)
        .onClick(() => {
          this.closeKeyboard();
          this.setupVisible = !this.setupVisible;
        })
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 16, bottom: 12 })
  }

  @Builder
  Setup() {
    Column({ space: 12 }) {
      Row({ space: 8 }) {
        TextInput({ text: this.host, placeholder: '电脑 IP，例如 192.168.1.10' })
          .type(InputType.Normal)
          .layoutWeight(1)
          .height(42)
          .borderRadius(12)
          .backgroundColor('#1A1F2B')
          .fontColor('#F3F4F6')
          .placeholderColor('#5B6474')
          .fontSize(14)
          .padding({ left: 12, right: 12 })
          .onChange((value: string) => {
            this.host = value;
          })

        TextInput({ text: this.port, placeholder: '端口' })
          .type(InputType.Number)
          .width(84)
          .height(42)
          .borderRadius(12)
          .backgroundColor('#1A1F2B')
          .fontColor('#F3F4F6')
          .placeholderColor('#5B6474')
          .fontSize(14)
          .padding({ left: 12, right: 12 })
          .onChange((value: string) => {
            this.port = value;
          })
      }
      .width('100%')

      Button(this.connState === STATE_CONNECTED ? '断开连接' :
        (this.connState === STATE_CONNECTING ? '连接中…' : '连接电脑'))
        .width('100%')
        .height(42)
        .borderRadius(12)
        .fontSize(15)
        .backgroundColor(this.connState === STATE_CONNECTED ? '#2A171C' : '#2563EB')
        .fontColor(this.connState === STATE_CONNECTED ? '#F87171' : '#FFFFFF')
        .enabled(this.connState !== STATE_CONNECTING)
        .onClick(() => {
          this.handleConnectClick();
        })

      Row() {
        Text('指针速度')
          .fontSize(13)
          .fontColor('#8B93A1')
          .width(62)
        Slider({ value: this.sensitivity, min: 0.3, max: 3, step: 0.05, style: SliderStyle.OutSet })
          .layoutWeight(1)
          .selectedColor('#2563EB')
          .onChange((value: number, mode: SliderChangeMode) => {
            this.sensitivity = value;
            this.engine.sensitivity = value;
          })
        Text(this.sensitivity.toFixed(2))
          .fontSize(12)
          .fontColor('#5B6474')
          .width(38)
          .textAlign(TextAlign.End)
      }
      .width('100%')

      Row() {
        Text('自然滚动（内容跟随手指）')
          .fontSize(13)
          .fontColor('#8B93A1')
          .layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.natural })
          .selectedColor('#2563EB')
          .onChange((isOn: boolean) => {
            this.natural = isOn;
            this.engine.naturalScroll = isOn;
          })
      }
      .width('100%')
    }
    .padding(14)
    .backgroundColor('#13161E')
    .borderRadius(18)
    .border({ width: 1, color: '#1D2230' })
    .margin({ left: 16, right: 16, bottom: 12 })
  }

  @Builder
  Pad() {
    Stack() {
      Column() {
        Text(this.connState === STATE_CONNECTED ? '轻点左键 · 双击拖动 · 双指滚动' : '连接电脑后即可作为触控板使用')
          .fontSize(13)
          .fontColor('#3C4454')
      }

      if (this.dragging) {
        Text('拖拽中')
          .fontSize(11)
          .fontColor('#BFDBFE')
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .backgroundColor('#1E40AF')
          .borderRadius(10)
          .position({ x: 14, y: 14 })
      }

      if (this.rippleVisible) {
        Circle()
          .width(72)
          .height(72)
          .fill('#FFFFFF')
          .opacity(this.rippleOpacity)
          .scale({ x: this.rippleScale, y: this.rippleScale })
          .position({ x: this.rippleX - 36, y: this.rippleY - 36 })
      }
    }
    .width('100%')
    .layoutWeight(1)
    .backgroundColor('#101319')
    .borderRadius(26)
    .border({ width: 1, color: this.dragging ? '#2B4C8C' : '#1D2230' })
    .margin({ left: 16, right: 16, bottom: 8 })
    .onTouch((event: TouchEvent) => {
      this.handleTouchEvent(event);
    })
  }

  @Builder
  Footer() {
    Text('单指移动 · 轻点=左键 · 双击后拖动=拖拽 · 双指滑动=滚动 · 双指轻点=右键 · 三指轻点=中键')
      .fontSize(10)
      .fontColor('#4A5262')
      .textAlign(TextAlign.Center)
      .maxLines(2)
      .padding({ left: 24, right: 24, bottom: 10 })
  }

  @Builder
  KeyboardBar() {
    Column({ space: 6 }) {
      Row({ space: 6 }) {
        this.ActionKey('Esc', () => {
          this.pressActionKey('esc');
        })
        // 修饰键直接读取状态，@Builder 传值不会随状态刷新
        Button('Ctrl')
          .fontSize(12)
          .fontWeight(this.kbCtrl ? FontWeight.Bold : FontWeight.Normal)
          .layoutWeight(1)
          .height(38)
          .padding(0)
          .backgroundColor(this.kbCtrl ? '#2563EB' : '#1A1F2B')
          .fontColor(this.kbCtrl ? '#FFFFFF' : '#C9D0DB')
          .borderRadius(10)
          .onClick(() => {
            this.kbCtrl = !this.kbCtrl;
            this.keepKeyboardFocus();
          })
        Button('Shift')
          .fontSize(12)
          .fontWeight(this.kbShift ? FontWeight.Bold : FontWeight.Normal)
          .layoutWeight(1)
          .height(38)
          .padding(0)
          .backgroundColor(this.kbShift ? '#2563EB' : '#1A1F2B')
          .fontColor(this.kbShift ? '#FFFFFF' : '#C9D0DB')
          .borderRadius(10)
          .onClick(() => {
            this.kbShift = !this.kbShift;
            this.keepKeyboardFocus();
          })
        Button('Alt')
          .fontSize(12)
          .fontWeight(this.kbAlt ? FontWeight.Bold : FontWeight.Normal)
          .layoutWeight(1)
          .height(38)
          .padding(0)
          .backgroundColor(this.kbAlt ? '#2563EB' : '#1A1F2B')
          .fontColor(this.kbAlt ? '#FFFFFF' : '#C9D0DB')
          .borderRadius(10)
          .onClick(() => {
            this.kbAlt = !this.kbAlt;
            this.keepKeyboardFocus();
          })
      }
      .width('100%')

      Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
        ForEach(this.fKeys, (name: string) => {
          this.FunctionKey(name)
        }, (name: string) => name)
      }
      .width('100%')

      // 隐藏的输入框只负责拉起系统键盘并接收字符；放在按键区最底部，
      // 即使系统采用整体上移的避让方式，也能把上方按键整块带出来
      TextInput({ text: this.kbText })
        .id('rmKeyboardInput')
        .type(InputType.Normal)
        .width(1)
        .height(1)
        .opacity(0)
        .enterKeyType(EnterKeyType.Send)
        .enablePreviewText(false)
        .defaultFocus(true)
        .onChange((value: string) => {
          this.handleKeyboardText(value);
        })
        .onSubmit((enterKey: EnterKeyType, event: SubmitEvent) => {
          // 系统键盘的回车直接送到电脑，并保持键盘不收起
          event.keepEditableState();
          this.pressActionKey('enter');
        })
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 6, bottom: 6 })
    .backgroundColor('#0F131A')
    .border({ width: { top: 1 }, color: '#1D2230' })
  }

  @Builder
  FunctionKey(name: string) {
    Button(name.toUpperCase())
      .fontSize(12)
      .width(46)
      .height(34)
      .margin({ right: 6, bottom: 6 })
      .padding(0)
      .backgroundColor('#1A1F2B')
      .fontColor('#C9D0DB')
      .borderRadius(10)
      .onClick(() => {
        this.pressActionKey(name);
        this.keepKeyboardFocus();
      })
  }

  @Builder
  ActionKey(label: string, action: () => void) {
    Button(label)
      .fontSize(12)
      .layoutWeight(1)
      .height(38)
      .padding(0)
      .backgroundColor('#1A1F2B')
      .fontColor('#C9D0DB')
      .borderRadius(10)
      .onClick(() => {
        action();
        this.keepKeyboardFocus();
      })
  }

  private applyEngineConfig(): void {
    this.engine.sensitivity = this.sensitivity;
    this.engine.naturalScroll = this.natural;
  }

  private statusColor(): string {
    if (this.connState === STATE_CONNECTED) {
      return '#34D399';
    }
    if (this.connState === STATE_CONNECTING) {
      return '#FBBF24';
    }
    if (this.connState === STATE_ERROR) {
      return '#F87171';
    }
    return '#4B5563';
  }

  private handleState(state: string, message: string): void {
    if (state === 'connecting') {
      this.connState = STATE_CONNECTING;
      this.statusText = `正在连接 ${message}`;
      return;
    }
    if (state === 'connected') {
      this.connState = STATE_CONNECTED;
      this.statusText = `已连接 ${message}`;
      this.setupVisible = false;
      this.setKeepScreenOn(true);
      return;
    }
    if (state === 'closed') {
      this.connState = STATE_IDLE;
      this.statusText = '连接已断开';
      this.setupVisible = true;
    } else {
      this.connState = STATE_ERROR;
      this.statusText = message.length > 0 ? message : '连接失败';
      this.setupVisible = true;
    }
    this.closeKeyboard();
    this.engine.cancel();
    this.setKeepScreenOn(false);
  }

  private handleConnectClick(): void {
    if (this.connState === STATE_CONNECTED) {
      this.client.close();
      return;
    }
    const host = this.host.trim();
    const port = Number.parseInt(this.port, 10);
    if (!/^([0-9]{1,3}\.){3}[0-9]{1,3}$/.test(host)) {
      this.connState = STATE_ERROR;
      this.statusText = '请输入有效的 IPv4 地址';
      return;
    }
    if (!(port > 0 && port <= 65535)) {
      this.connState = STATE_ERROR;
      this.statusText = '端口无效';
      return;
    }
    this.client.connect(host, port).catch((err: BusinessError) => {
      this.handleState('error', err.message ? err.message : '连接失败');
    });
  }

  private setKeepScreenOn(on: boolean): void {
    const win = this.mainWindow;
    if (win === null) {
      return;
    }
    win.setWindowKeepScreenOn(on).catch((err: BusinessError) => {
      console.warn(`setWindowKeepScreenOn failed: ${err.code}`);
    });
  }

  private handleTouchEvent(event: TouchEvent): void {
    if (this.connState !== STATE_CONNECTED) {
      return;
    }
    if (this.keyboardActive) {
      // 触摸触控板区域视为「点击其他区域」，先收起键盘，本次触摸不再下发
      this.closeKeyboard();
      return;
    }
    if (event.type === TouchType.Cancel) {
      this.engine.cancel();
      return;
    }
    const now = Date.now();
    const changed = event.changedTouches;
    for (let i = 0; i < changed.length; i++) {
      const touch = changed[i];
      if (event.type === TouchType.Down) {
        this.engine.down(touch.x, touch.y, touch.id, now);
      } else if (event.type === TouchType.Move) {
        this.engine.move(touch.x, touch.y, touch.id, now);
      } else {
        this.engine.up(touch.x, touch.y, touch.id, now);
      }
    }
    this.engine.flush();
  }

  private toggleKeyboard(): void {
    if (this.connState !== STATE_CONNECTED) {
      return;
    }
    if (this.keyboardActive) {
      this.closeKeyboard();
      return;
    }
    this.kbText = '';
    this.lastKbText = '';
    this.resetModifiers();
    this.keyboardActive = true;
    // 输入框随本轮渲染创建，延后一帧再请求焦点才能拉起系统键盘
    setTimeout(() => {
      try {
        this.getUIContext().getFocusController().requestFocus('rmKeyboardInput');
      } catch (err) {
        console.warn('requestFocus failed');
      }
    }, 60);
  }

  private closeKeyboard(): void {
    if (!this.keyboardActive) {
      return;
    }
    this.keyboardActive = false;
    this.kbText = '';
    this.lastKbText = '';
    this.resetModifiers();
    try {
      this.getUIContext().getFocusController().clearFocus();
    } catch (err) {
      console.warn('clearFocus failed');
    }
  }

  private keepKeyboardFocus(): void {
    try {
      this.getUIContext().getFocusController().requestFocus('rmKeyboardInput');
    } catch (err) {
      console.warn('requestFocus failed');
    }
  }

  private currentModifiers(): string[] {
    const mods: string[] = [];
    if (this.kbCtrl) {
      mods.push('ctrl');
    }
    if (this.kbShift) {
      mods.push('shift');
    }
    if (this.kbAlt) {
      mods.push('alt');
    }
    return mods;
  }

  private resetModifiers(): void {
    this.kbCtrl = false;
    this.kbShift = false;
    this.kbAlt = false;
  }

  private pressActionKey(key: string): void {
    const mods = this.currentModifiers();
    this.client.sendCombo(mods, key);
    this.resetModifiers();
  }

  private handleKeyboardText(value: string): void {
    const oldChars = Array.from(this.lastKbText);
    const newChars = Array.from(value);
    let prefix = 0;
    while (prefix < oldChars.length && prefix < newChars.length && oldChars[prefix] === newChars[prefix]) {
      prefix++;
    }
    const removed = oldChars.length - prefix;
    if (removed > 0) {
      this.client.sendBackspace(removed);
    }
    if (prefix < newChars.length) {
      const added = newChars.slice(prefix);
      const mods = this.currentModifiers();
      if (mods.length > 0) {
        // 修饰键只作用于接下来的第一个字符，发送后立即弹起
        this.client.sendCombo(mods, added[0]);
        if (added.length > 1) {
          this.client.sendText(added.slice(1).join(''));
        }
        this.resetModifiers();
      } else {
        this.client.sendText(added.join(''));
      }
    }
    this.lastKbText = value;
    this.kbText = value;
  }

  private showRipple(x: number, y: number): void {
    this.rippleX = x;
    this.rippleY = y;
    this.rippleVisible = true;
    this.rippleScale = 0.45;
    this.rippleOpacity = 0.5;
    this.getUIContext().animateTo({ duration: 420, curve: Curve.Friction }, () => {
      this.rippleScale = 1.5;
      this.rippleOpacity = 0;
    });
    if (this.rippleTimer >= 0) {
      clearTimeout(this.rippleTimer);
    }
    this.rippleTimer = setTimeout(() => {
      this.rippleVisible = false;
      this.rippleTimer = -1;
    }, 440);
  }
}
