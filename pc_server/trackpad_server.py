#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
RemoteMouse 电脑端服务端（Windows）

与鸿蒙 App「远程触控板」配合使用：手机通过局域网 TCP 连接本程序，
本程序把收到的触控板事件翻译成 Windows 鼠标动作（SendInput）。

启动：
    python trackpad_server.py --port 8765

协议：每条消息一行 JSON，以 \\n 结尾
    {"t":"m","dx":1.2,"dy":-3.4}       相对移动（像素，可为小数，内部累计取整）
    {"t":"btn","b":1,"d":true}         按键按下/抬起（1 左 / 2 右 / 3 中）
    {"t":"click","b":1}                单击
    {"t":"scroll","dx":0,"dy":33.2}    滚动，120 为一格（dy>0 向上）
    {"t":"text","s":"abc"}             键盘输入的文字（按 Unicode 逐字发键）
    {"t":"bs","n":2}                   退格 n 次
    {"t":"combo","mods":["ctrl"],"k":"c"}  组合键，k 为字符或 backspace/enter/tab/esc/f1~f12

提示：
  * 首次运行 Windows 会弹出防火墙提示，请勾选「专用网络」并允许访问。
  * 如果目标窗口是「以管理员身份运行」的程序，本服务也需要用管理员权限启动，
    否则 Windows 的 UIPI 机制会拦截 SendInput。
  * 指针移动使用 SetCursorPos 直接定位，不受系统「提高指针精确度」影响；
    指针速度与加速度完全由 App 端的滑杆控制。
"""

from __future__ import annotations

import argparse
import atexit
import ctypes
import json
import socket
import socketserver
import sys
import threading
from ctypes import wintypes

if sys.platform != "win32":
    raise SystemExit("该服务端使用 Windows SendInput 控制鼠标，仅支持 Windows。")


# ----------------------------------------------------------------------------
# Win32 SendInput 定义
# ----------------------------------------------------------------------------

ULONG_PTR = ctypes.c_ulonglong if ctypes.sizeof(ctypes.c_void_p) == 8 else ctypes.c_ulong


class MOUSEINPUT(ctypes.Structure):
    _fields_ = [
        ("dx", wintypes.LONG),
        ("dy", wintypes.LONG),
        ("mouseData", wintypes.DWORD),
        ("dwFlags", wintypes.DWORD),
        ("time", wintypes.DWORD),
        ("dwExtraInfo", ULONG_PTR),
    ]


class KEYBDINPUT(ctypes.Structure):
    _fields_ = [
        ("wVk", wintypes.WORD),
        ("wScan", wintypes.WORD),
        ("dwFlags", wintypes.DWORD),
        ("time", wintypes.DWORD),
        ("dwExtraInfo", ULONG_PTR),
    ]


class HARDWAREINPUT(ctypes.Structure):
    _fields_ = [
        ("uMsg", wintypes.DWORD),
        ("wParamL", wintypes.WORD),
        ("wParamH", wintypes.WORD),
    ]


class _INPUTUNION(ctypes.Union):
    _fields_ = [("mi", MOUSEINPUT), ("ki", KEYBDINPUT), ("hi", HARDWAREINPUT)]


class INPUT(ctypes.Structure):
    _fields_ = [("type", wintypes.DWORD), ("u", _INPUTUNION)]


INPUT_MOUSE = 0
MOUSEEVENTF_MOVE = 0x0001
MOUSEEVENTF_LEFTDOWN = 0x0002
MOUSEEVENTF_LEFTUP = 0x0004
MOUSEEVENTF_RIGHTDOWN = 0x0008
MOUSEEVENTF_RIGHTUP = 0x0010
MOUSEEVENTF_MIDDLEDOWN = 0x0020
MOUSEEVENTF_MIDDLEUP = 0x0040
MOUSEEVENTF_WHEEL = 0x0800
MOUSEEVENTF_HWHEEL = 0x1000

INPUT_KEYBOARD = 1
KEYEVENTF_KEYUP = 0x0002
KEYEVENTF_UNICODE = 0x0004

VK_BACK = 0x08
VK_TAB = 0x09
VK_RETURN = 0x0D
VK_SHIFT = 0x10
VK_CONTROL = 0x11
VK_MENU = 0x12
VK_ESCAPE = 0x1B

KEY_NAMES = {
    "backspace": VK_BACK,
    "enter": VK_RETURN,
    "tab": VK_TAB,
    "esc": VK_ESCAPE,
}

# F1..F12 对应 VK_F1(0x70) .. VK_F12(0x7B)
for _index in range(1, 13):
    KEY_NAMES[f"f{_index}"] = 0x6F + _index

WHEEL_DELTA = 120

BUTTON_FLAGS = {
    1: (MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP),
    2: (MOUSEEVENTF_RIGHTDOWN, MOUSEEVENTF_RIGHTUP),
    3: (MOUSEEVENTF_MIDDLEDOWN, MOUSEEVENTF_MIDDLEUP),
}

user32 = ctypes.WinDLL("user32", use_last_error=True)
user32.SendInput.argtypes = (wintypes.UINT, ctypes.POINTER(INPUT), ctypes.c_int)
user32.SendInput.restype = wintypes.UINT


class POINT(ctypes.Structure):
    _fields_ = [("x", wintypes.LONG), ("y", wintypes.LONG)]


user32.GetCursorPos.argtypes = (ctypes.POINTER(POINT),)
user32.GetCursorPos.restype = wintypes.BOOL
user32.SetCursorPos.argtypes = (wintypes.INT, wintypes.INT)
user32.SetCursorPos.restype = wintypes.BOOL
user32.VkKeyScanW.argtypes = (wintypes.WCHAR,)
user32.VkKeyScanW.restype = ctypes.c_short

_MOUSE_INPUT_SIZE = ctypes.sizeof(INPUT)
_KEY_INPUT_SIZE = ctypes.sizeof(INPUT)


def _send_mouse(dx: int = 0, dy: int = 0, data: int = 0, flags: int = 0) -> None:
    item = INPUT(type=INPUT_MOUSE)
    item.u.mi = MOUSEINPUT(dx, dy, data & 0xFFFFFFFF, flags, 0, 0)
    if user32.SendInput(1, ctypes.byref(item), _MOUSE_INPUT_SIZE) != 1:
        raise ctypes.WinError(ctypes.get_last_error())


def _send_key(vk: int = 0, scan: int = 0, flags: int = 0) -> None:
    item = INPUT(type=INPUT_KEYBOARD)
    item.u.ki = KEYBDINPUT(vk, scan & 0xFFFF, flags, 0, 0)
    if user32.SendInput(1, ctypes.byref(item), _KEY_INPUT_SIZE) != 1:
        raise ctypes.WinError(ctypes.get_last_error())


class Mouse:
    """把浮点增量、滚轮单位转换为 SendInput 调用，负责小数累计与按键状态。"""

    MAX_STEPS_PER_PACKET = 8

    def __init__(self) -> None:
        self._fx = 0.0
        self._fy = 0.0
        self._fsx = 0.0
        self._fsy = 0.0
        self._down = set()

    def move(self, dx: float, dy: float) -> None:
        """按像素移动指针。

        这里故意不用 SendInput 的相对移动：相对移动会被系统的鼠标加速
        （“提高指针精确度”）再加工一次，还会与真实鼠标的输入相互合并，
        结果就是速度忽快忽慢、指针一动一顿。改成 GetCursorPos + SetCursorPos
        直接给出目标坐标，位移完全由 App 端决定，像素级可控且没有额外抖动。
        """
        self._fx += dx
        self._fy += dy
        ix = int(self._fx)
        iy = int(self._fy)
        if ix == 0 and iy == 0:
            return
        self._fx -= ix
        self._fy -= iy

        point = POINT()
        if user32.GetCursorPos(ctypes.byref(point)) and user32.SetCursorPos(point.x + ix, point.y + iy):
            return
        # 极端情况下（例如指针被独占）退回相对移动
        _send_mouse(dx=ix, dy=iy, flags=MOUSEEVENTF_MOVE)

    def scroll(self, dx: float, dy: float) -> None:
        self._fsy += dy
        self._fsx += dx
        steps = 0
        while abs(self._fsy) >= WHEEL_DELTA and steps < self.MAX_STEPS_PER_PACKET:
            step = WHEEL_DELTA if self._fsy > 0 else -WHEEL_DELTA
            _send_mouse(data=step, flags=MOUSEEVENTF_WHEEL)
            self._fsy -= step
            steps += 1
        while abs(self._fsx) >= WHEEL_DELTA and steps < self.MAX_STEPS_PER_PACKET:
            step = WHEEL_DELTA if self._fsx > 0 else -WHEEL_DELTA
            _send_mouse(data=step, flags=MOUSEEVENTF_HWHEEL)
            self._fsx -= step
            steps += 1

    def button(self, button: int, down: bool) -> None:
        flags = BUTTON_FLAGS.get(button)
        if flags is None:
            return
        if down:
            self._down.add(button)
            _send_mouse(flags=flags[0])
        else:
            self._down.discard(button)
            _send_mouse(flags=flags[1])

    def click(self, button: int) -> None:
        self.button(button, True)
        self.button(button, False)

    def release_all(self) -> None:
        for button in list(self._down):
            try:
                self.button(button, False)
            except OSError:
                pass


class Keyboard:
    """把 App 端输入的文字翻译成 SendInput 键盘事件。

    文字走 KEYEVENTF_UNICODE 直接发送字符码位，不受电脑当前键盘布局影响，
    中文、符号、大小写都能原样输入。
    """

    def _press(self, vk: int) -> None:
        _send_key(vk=vk)
        _send_key(vk=vk, flags=KEYEVENTF_KEYUP)

    def text(self, text: str) -> None:
        for ch in text:
            if ch in ("\n", "\r"):
                self._press(VK_RETURN)
                continue
            if ch == "\t":
                self._press(VK_TAB)
                continue
            raw = ch.encode("utf-16-le")
            # 基本平面外的字符需要按 UTF-16 代理对逐个发送
            for i in range(0, len(raw), 2):
                unit = raw[i] | (raw[i + 1] << 8)
                _send_key(scan=unit, flags=KEYEVENTF_UNICODE)
                _send_key(scan=unit, flags=KEYEVENTF_UNICODE | KEYEVENTF_KEYUP)

    def backspace(self, count: int = 1) -> None:
        for _ in range(max(0, min(int(count), 64))):
            self._press(VK_BACK)

    def combo(self, mods, key: str) -> None:
        """按下修饰键 + key，发送后立即弹起修饰键。

        key 为单个字符时用 VkKeyScanW 求出对应的虚拟键码（例如 "c" -> VK_C），
        功能键则直接查表；不支持映射的字符（如中文）退化为直接输入该字符。
        """
        mods = {str(m).lower() for m in (mods or [])}
        if key in KEY_NAMES:
            vk = KEY_NAMES[key]
            need_shift = False
        elif len(key) == 1:
            scan = user32.VkKeyScanW(key)
            if scan == -1:
                self.text(key)
                return
            vk = scan & 0xFF
            need_shift = bool((scan >> 8) & 1)
        else:
            self.text(key)
            return

        held = []
        if "ctrl" in mods:
            held.append(VK_CONTROL)
        if "alt" in mods:
            held.append(VK_MENU)
        if "shift" in mods or need_shift:
            held.append(VK_SHIFT)
        for modifier in held:
            _send_key(vk=modifier)
        _send_key(vk=vk)
        _send_key(vk=vk, flags=KEYEVENTF_KEYUP)
        for modifier in reversed(held):
            _send_key(vk=modifier, flags=KEYEVENTF_KEYUP)


# ----------------------------------------------------------------------------
# TCP 服务
# ----------------------------------------------------------------------------


class TrackpadServer(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True

    def __init__(self, address, handler) -> None:
        super().__init__(address, handler)
        self.mouse = Mouse()
        self.keyboard = Keyboard()
        self.lock = threading.Lock()

    def dispatch(self, msg: dict) -> None:
        kind = msg.get("t", msg.get("type", ""))
        with self.lock:
            if kind in ("m", "move"):
                self.mouse.move(_num(msg.get("dx")), _num(msg.get("dy")))
            elif kind in ("scroll", "wheel"):
                self.mouse.scroll(_num(msg.get("dx")), _num(msg.get("dy")))
            elif kind == "click":
                self.mouse.click(int(_num(msg.get("b"), 1.0)))
            elif kind in ("btn", "button"):
                down = msg.get("d", msg.get("down", True))
                self.mouse.button(int(_num(msg.get("b"), 1.0)), bool(down))
            elif kind == "text":
                self.keyboard.text(str(msg.get("s", "")))
            elif kind in ("bs", "backspace"):
                self.keyboard.backspace(int(_num(msg.get("n"), 1.0)))
            elif kind == "combo":
                self.keyboard.combo(msg.get("mods", []), str(msg.get("k", "")))

    def release_all(self) -> None:
        with self.lock:
            self.mouse.release_all()


def _num(value, default: float = 0.0) -> float:
    try:
        number = float(value)
    except (TypeError, ValueError):
        return default
    if number != number:  # NaN
        return default
    return max(-10000.0, min(10000.0, number))


class Handler(socketserver.StreamRequestHandler):
    def setup(self) -> None:
        super().setup()
        try:
            self.request.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        except OSError:
            pass

    def handle(self) -> None:
        server = self.server
        peer = f"{self.client_address[0]}:{self.client_address[1]}"
        print(f"[+] 手机已连接：{peer}", flush=True)
        try:
            self.wfile.write(b'{"t":"hello","name":"RemoteMouse"}\n')
            self.wfile.flush()
        except OSError:
            pass

        try:
            for raw in self.rfile:
                raw = raw.strip()
                if not raw:
                    continue
                try:
                    msg = json.loads(raw.decode("utf-8", "ignore"))
                except ValueError:
                    continue
                if not isinstance(msg, dict):
                    continue
                try:
                    server.dispatch(msg)
                except OSError as exc:
                    print(f"[!] 发送鼠标事件失败：{exc}", flush=True)
        except (ConnectionResetError, ConnectionAbortedError, OSError):
            pass
        finally:
            server.release_all()
            print(f"[-] 连接断开：{peer}", flush=True)


def local_ipv4_addresses() -> list:
    addresses = set()
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            ip = info[4][0]
            if not ip.startswith("127."):
                addresses.add(ip)
    except OSError:
        pass
    try:
        probe = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        probe.connect(("8.8.8.8", 80))
        addresses.add(probe.getsockname()[0])
        probe.close()
    except OSError:
        pass
    return sorted(addresses)


def _boost_scheduling() -> None:
    """降低 Windows 线程调度/计时器粒度带来的处理抖动。"""
    try:
        kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel32.GetCurrentProcess.restype = wintypes.HANDLE
        kernel32.SetPriorityClass.argtypes = (wintypes.HANDLE, wintypes.DWORD)
        kernel32.SetPriorityClass(kernel32.GetCurrentProcess(), 0x00008000)  # ABOVE_NORMAL_PRIORITY_CLASS
    except OSError:
        pass
    try:
        winmm = ctypes.WinDLL("winmm")
        winmm.timeBeginPeriod(1)
        atexit.register(winmm.timeEndPeriod, 1)
    except OSError:
        pass


def main() -> None:
    parser = argparse.ArgumentParser(description="RemoteMouse 电脑端服务端")
    parser.add_argument("--host", default="0.0.0.0", help="监听地址，默认 0.0.0.0")
    parser.add_argument("--port", type=int, default=8765, help="监听端口，默认 8765")
    args = parser.parse_args()

    _boost_scheduling()
    server = TrackpadServer((args.host, args.port), Handler)
    atexit.register(server.release_all)

    print("=" * 52)
    print("  RemoteMouse 电脑端服务已启动")
    print(f"  监听端口：{args.port}")
    print("  请在手机 App 中填入以下任一地址：")
    for ip in local_ipv4_addresses():
        print(f"    {ip}")
    print("  手机与电脑需在同一局域网；首次运行请允许防火墙「专用网络」访问。")
    print("  按 Ctrl+C 停止服务。")
    print("=" * 52, flush=True)

    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\n正在停止服务…", flush=True)
    finally:
        server.release_all()
        server.server_close()


if __name__ == "__main__":
    main()
