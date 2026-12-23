import { socket } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0000;
const TAG: string = 'RemoteMouse';

/**
 * 与电脑端服务（pc_server/trackpad_server.py）通信的 TCP 客户端。
 * 协议：每条消息为一行 JSON，以 \n 结尾。
 *   {"t":"m","dx":1.2,"dy":-3.4}        相对移动（像素，可为小数）
 *   {"t":"btn","b":1,"d":true}          按键按下/抬起（1 左 2 右 3 中）
 *   {"t":"click","b":1}                 单击
 *   {"t":"scroll","dx":0,"dy":33.2}     滚动（120 为一格）
 *   {"t":"text","s":"abc"}              键盘输入的文字（逐字发送）
 *   {"t":"bs","n":2}                    退格
 *   {"t":"combo","mods":["ctrl"],"k":"c"}  组合键，k 为字符或功能键名
 */
export class TrackpadClient {
  private tcp: socket.TCPSocket | null = null;
  private connected: boolean = false;
  private host: string = '';
  private port: number = 8765;
  private queue: string[] = [];
  private pumping: boolean = false;

  /**
   * 连接状态回调
   * state: connecting | connected | closed | error
   */
  onStateChange: (state: string, message: string) => void = (state: string, message: string) => {
  };

  isConnected(): boolean {
    return this.connected;
  }

  async connect(host: string, port: number): Promise<void> {
    await this.close(true);
    this.host = host;
    this.port = port;
    this.onStateChange('connecting', `${host}:${port}`);

    const tcp = socket.constructTCPSocketInstance();
    this.tcp = tcp;

    tcp.on('close', () => {
      if (this.tcp !== tcp) {
        return;
      }
      this.connected = false;
      this.onStateChange('closed', '');
    });
    tcp.on('error', (err: BusinessError) => {
      if (this.tcp !== tcp) {
        return;
      }
      this.connected = false;
      this.onStateChange('error', `网络错误 ${err.code}`);
    });

    try {
      await tcp.connect({
        address: { address: host, port: port, family: 1 },
        timeout: 5000
      });
      // 关闭 Nagle 算法，避免小包被延迟合并造成指针抖动
      try {
        await tcp.setExtraOptions({ TCPNoDelay: true, keepAlive: true, OOBInline: false });
      } catch (err) {
        hilog.warn(DOMAIN, TAG, 'setExtraOptions failed: %{public}s', JSON.stringify(err));
      }
      this.connected = true;
      this.onStateChange('connected', `${host}:${port}`);
    } catch (err) {
      const e = err as BusinessError;
      hilog.error(DOMAIN, TAG, 'connect failed: %{public}s', JSON.stringify(err));
      this.connected = false;
      this.tcp = null;
      this.onStateChange('error', e.message ? e.message : '连接失败，请检查 IP、端口与防火墙');
    }
  }

  async close(silent: boolean = false): Promise<void> {
    const tcp = this.tcp;
    this.tcp = null;
    this.connected = false;
    this.queue = [];
    if (tcp !== null) {
      try {
        tcp.off('close');
        tcp.off('error');
      } catch (err) {
        hilog.warn(DOMAIN, TAG, 'off failed');
      }
      try {
        await tcp.close();
      } catch (err) {
        hilog.warn(DOMAIN, TAG, 'close failed: %{public}s', JSON.stringify(err));
      }
    }
    if (!silent) {
      this.onStateChange('closed', '');
    }
  }

  sendMove(dx: number, dy: number): void {
    this.send(`{"t":"m","dx":${dx.toFixed(2)},"dy":${dy.toFixed(2)}}\n`);
  }

  sendScroll(dx: number, dy: number): void {
    this.send(`{"t":"scroll","dx":${dx.toFixed(2)},"dy":${dy.toFixed(2)}}\n`);
  }

  sendButton(button: number, down: boolean): void {
    this.send(`{"t":"btn","b":${button},"d":${down}}\n`);
  }

  sendClick(button: number): void {
    this.send(`{"t":"click","b":${button}}\n`);
  }

  sendText(text: string): void {
    if (text.length === 0) {
      return;
    }
    this.send(`{"t":"text","s":"${TrackpadClient.escape(text)}"}\n`);
  }

  sendBackspace(count: number): void {
    if (count <= 0) {
      return;
    }
    this.send(`{"t":"bs","n":${count}}\n`);
  }

  /**
   * 带修饰键的按键。
   * key 为单个字符（如 "c"）或功能键名（"backspace" / "enter" / "tab" / "esc"）
   */
  sendCombo(mods: string[], key: string): void {
    if (key.length === 0) {
      return;
    }
    const parts: string[] = [];
    for (let i = 0; i < mods.length; i++) {
      parts.push(`"${mods[i]}"`);
    }
    this.send(`{"t":"combo","mods":[${parts.join(',')}],"k":"${TrackpadClient.escape(key)}"}\n`);
  }

  private static escape(text: string): string {
    return text
      .replace(/\\/g, '\\\\')
      .replace(/"/g, '\\"')
      .replace(/\n/g, '\\n')
      .replace(/\r/g, '\\r')
      .replace(/\t/g, '\\t');
  }

  private send(text: string): void {
    if (this.tcp === null || !this.connected) {
      return;
    }
    // 队列化发送：同一时刻只允许一个 send 在途，避免乱序与并发写冲突
    this.queue.push(text);
    if (this.queue.length > 240) {
      this.queue.splice(0, this.queue.length - 240);
    }
    if (!this.pumping) {
      this.pump();
    }
  }

  private async pump(): Promise<void> {
    this.pumping = true;
    try {
      while (this.queue.length > 0) {
        const tcp = this.tcp;
        if (tcp === null || !this.connected) {
          break;
        }
        // 把当前队列里积压的消息合并成一次发送，减少系统调用与网络包数量
        const chunk = this.queue.join('');
        this.queue = [];
        try {
          await tcp.send({ data: chunk });
        } catch (err) {
          hilog.warn(DOMAIN, TAG, 'send failed: %{public}s', JSON.stringify(err));
          break;
        }
      }
    } finally {
      this.pumping = false;
    }
  }
}
