/**
 * 触控板手势引擎：把手机屏幕上的原始触摸事件翻译成「笔记本触控板」的语义。
 *
 * 支持的交互（与笔记本触控板一致，且不依赖任何物理按键）：
 *  - 单指滑动            -> 移动鼠标指针（带速度自适应加速）
 *  - 单指轻点            -> 左键单击
 *  - 快速双击后按住拖动  -> 按住左键拖拽（松手结束）
 *  - 双指上下/左右滑动   -> 垂直/水平滚动（支持自然滚动）
 *  - 双指轻点            -> 右键单击
 *  - 三指轻点            -> 中键单击
 *
 * 坐标单位：传入的 x/y 为 vp；移动量按 pxPerVp 换算为像素后交给服务端。
 */

export interface PadPoint {
  x: number;
  y: number;
}

interface PadFinger {
  id: number;
  x: number;
  y: number;
}

const MODE_IDLE: number = 0;
const MODE_SINGLE: number = 1;
const MODE_SCROLL: number = 2;
const MODE_MULTI: number = 3;

const TAP_MOVE_LIMIT: number = 12;      // 轻点允许的最大位移（vp）
const TAP_TIME_LIMIT: number = 320;     // 轻点允许的最长时间（ms）
const DOUBLE_TAP_WINDOW: number = 330;  // 双击判定窗口（ms）
const DRAG_START_DISTANCE: number = 6;  // 双击后开始拖拽的位移（vp）
const MOVE_DEAD_ZONE: number = 1.2;     // 单指起始抖动过滤（vp）

export class TrackpadEngine {
  // 输出回调
  onMove: (dx: number, dy: number) => void = (dx: number, dy: number) => {
  };
  onScroll: (dx: number, dy: number) => void = (dx: number, dy: number) => {
  };
  onButton: (button: number, down: boolean) => void = (button: number, down: boolean) => {
  };
  onClick: (button: number) => void = (button: number) => {
  };
  onTap: (x: number, y: number) => void = (x: number, y: number) => {
  };

  // 可配置参数
  sensitivity: number = 1.0;
  naturalScroll: boolean = true;
  pxPerVp: number = 3.0;

  private fingers: PadFinger[] = [];
  private mode: number = MODE_IDLE;
  private seqStart: number = 0;
  private lastX: number = 0;
  private lastY: number = 0;
  private lastMoveTime: number = 0;
  private travel: number = 0;
  private smoothSpeed: number = 0;

  private pendingDx: number = 0;
  private pendingDy: number = 0;
  private pendingScrollX: number = 0;
  private pendingScrollY: number = 0;

  private dragging: boolean = false;
  private dragCandidate: boolean = false;
  private lastTapTime: number = 0;

  private scrollLastX: number = 0;
  private scrollLastY: number = 0;
  private lastPosX: number = 0;
  private lastPosY: number = 0;

  /** 手指按下 */
  down(x: number, y: number, id: number, time: number): void {
    this.lastPosX = x;
    this.lastPosY = y;
    if (this.indexOf(id) >= 0) {
      this.updateFinger(id, x, y);
    } else {
      this.fingers.push({ id: id, x: x, y: y });
    }

    if (this.mode === MODE_IDLE) {
      // 新的一次触点序列
      this.mode = MODE_SINGLE;
      this.seqStart = time;
      this.lastX = x;
      this.lastY = y;
      this.lastMoveTime = time;
      this.travel = 0;
      this.smoothSpeed = 0;
      this.dragging = false;
      const gap = time - this.lastTapTime;
      this.dragCandidate = gap > 30 && gap < DOUBLE_TAP_WINDOW;
      return;
    }

    if (this.fingers.length === 2) {
      this.mode = MODE_SCROLL;
      this.travel = 0;
      const c = this.centroid();
      this.scrollLastX = c.x;
      this.scrollLastY = c.y;
    } else if (this.fingers.length >= 3) {
      this.mode = MODE_MULTI;
      this.travel = 0;
      this.lastX = x;
      this.lastY = y;
    }
  }

  /** 手指移动 */
  move(x: number, y: number, id: number, time: number): void {
    this.updateFinger(id, x, y);
    this.lastPosX = x;
    this.lastPosY = y;

    if (this.mode === MODE_SINGLE && this.fingers.length === 1) {
      this.handleSingleMove(x, y, time);
      return;
    }
    if (this.mode === MODE_SCROLL && this.fingers.length >= 2) {
      this.handleScrollMove();
      return;
    }
    if (this.mode === MODE_MULTI) {
      const dx = x - this.lastX;
      const dy = y - this.lastY;
      this.lastX = x;
      this.lastY = y;
      this.travel += Math.sqrt(dx * dx + dy * dy);
    }
  }

  /** 手指抬起 */
  up(x: number, y: number, id: number, time: number): void {
    const index = this.indexOf(id);
    if (index >= 0) {
      this.fingers.splice(index, 1);
    }
    if (this.fingers.length > 0) {
      // 仍有手指在屏幕上，等全部抬起再结算手势
      return;
    }

    const duration = time - this.seqStart;
    const isTap = this.travel <= TAP_MOVE_LIMIT && duration <= TAP_TIME_LIMIT;

    if (this.mode === MODE_SINGLE) {
      if (this.dragging) {
        this.dragging = false;
        this.onButton(1, false);
        this.lastTapTime = 0;
      } else if (isTap) {
        this.onTap(this.lastPosX, this.lastPosY);
        this.onClick(1);
        this.lastTapTime = time;
      } else {
        this.lastTapTime = 0;
      }
    } else if (this.mode === MODE_SCROLL) {
      if (isTap) {
        this.onTap(this.lastPosX, this.lastPosY);
        this.onClick(2);
      }
      this.lastTapTime = 0;
    } else if (this.mode === MODE_MULTI) {
      if (isTap) {
        this.onTap(this.lastPosX, this.lastPosY);
        this.onClick(3);
      }
      this.lastTapTime = 0;
    }

    this.resetSequence();
  }

  /** 把累积的位移/滚动一次性发出（由 UI 以 ~120Hz 的定时器驱动） */
  flush(): void {
    const dx = this.pendingDx;
    const dy = this.pendingDy;
    if (Math.abs(dx) >= 0.02 || Math.abs(dy) >= 0.02) {
      this.pendingDx = 0;
      this.pendingDy = 0;
      this.onMove(dx, dy);
    }
    const sx = this.pendingScrollX;
    const sy = this.pendingScrollY;
    if (Math.abs(sx) >= 0.2 || Math.abs(sy) >= 0.2) {
      this.pendingScrollX = 0;
      this.pendingScrollY = 0;
      this.onScroll(sx, sy);
    }
  }

  /** 中断当前手势（断线、取消触摸时调用），必要时释放拖拽中的左键 */
  cancel(): void {
    if (this.dragging) {
      this.dragging = false;
      this.onButton(1, false);
    }
    this.fingers = [];
    this.resetSequence();
    this.pendingDx = 0;
    this.pendingDy = 0;
    this.pendingScrollX = 0;
    this.pendingScrollY = 0;
  }

  private resetSequence(): void {
    this.mode = MODE_IDLE;
    this.travel = 0;
    this.dragging = false;
    this.dragCandidate = false;
  }

  private handleSingleMove(x: number, y: number, time: number): void {
    const dx = x - this.lastX;
    const dy = y - this.lastY;
    this.lastX = x;
    this.lastY = y;

    const dist = Math.sqrt(dx * dx + dy * dy);
    this.travel += dist;
    if (this.travel < MOVE_DEAD_ZONE) {
      return;
    }

    if (this.dragCandidate && !this.dragging && this.travel > DRAG_START_DISTANCE) {
      this.dragging = true;
      this.onButton(1, true);
    }

    const dt = Math.max(time - this.lastMoveTime, 1);
    this.lastMoveTime = time;
    const speed = dist / dt; // vp / ms
    // 对速度做指数平滑，避免逐个事件的速度抖动导致加速倍率忽大忽小（视觉上的掉帧）
    this.smoothSpeed = this.smoothSpeed * 0.65 + speed * 0.35;
    // 慢速时约 1.6 倍，快速滑动最高约 3.2 倍，模拟触控板的指针加速曲线
    const accel = 0.55 + 0.85 * Math.min(this.smoothSpeed / 0.9, 1.6);

    const gain = this.sensitivity * accel * this.pxPerVp;
    this.pendingDx += dx * gain;
    this.pendingDy += dy * gain;
  }

  private handleScrollMove(): void {
    const c = this.centroid();
    const dx = c.x - this.scrollLastX;
    const dy = c.y - this.scrollLastY;
    this.scrollLastX = c.x;
    this.scrollLastY = c.y;

    const dist = Math.sqrt(dx * dx + dy * dy);
    this.travel += dist;
    if (dist < 0.1) {
      return;
    }

    // 每 1vp 手指位移对应约 3 个滚轮单位（120 = 一格），敏感度跟随指针速度设置
    const gain = 3.0 * this.sensitivity;
    if (this.naturalScroll) {
      this.pendingScrollY += dy * gain;
      this.pendingScrollX += dx * gain;
    } else {
      this.pendingScrollY -= dy * gain;
      this.pendingScrollX -= dx * gain;
    }
  }

  private centroid(): PadPoint {
    let sx = 0;
    let sy = 0;
    for (let i = 0; i < this.fingers.length; i++) {
      sx += this.fingers[i].x;
      sy += this.fingers[i].y;
    }
    const count = this.fingers.length > 0 ? this.fingers.length : 1;
    return { x: sx / count, y: sy / count };
  }

  private indexOf(id: number): number {
    for (let i = 0; i < this.fingers.length; i++) {
      if (this.fingers[i].id === id) {
        return i;
      }
    }
    return -1;
  }

  private updateFinger(id: number, x: number, y: number): void {
    const index = this.indexOf(id);
    if (index >= 0) {
      this.fingers[index].x = x;
      this.fingers[index].y = y;
    }
  }
}
