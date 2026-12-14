/**
 * 自绘线性图标库（UI 打磨 PR）：替代散落 UI 的裸 emoji 字符（📎 ✕ ▶ 🔍 等），
 * 统一沿仓库「免 emoji 自绘」风格（documentBubble 文件图标先例）。
 *
 * 全部用基础形状（Rect/Circle/Path）绘制，支持 size（vp）与 color 参数；
 * 无外部资源依赖，深浅底均以显式 color 传入保证对比度。
 */

/** 关闭 ✕：两根 45° 交叉圆角短线 */
@Component
export struct CloseIcon {
  iconSize: number = 16;
  iconColor: string = '#7D8E9E';
  lineWidth: number = 2;

  build() {
    Stack() {
      Rect()
        .width(this.iconSize * 0.72)
        .height(this.lineWidth)
        .radius(this.lineWidth / 2)
        .fill(this.iconColor)
        .rotate({ angle: 45 })
      Rect()
        .width(this.iconSize * 0.72)
        .height(this.lineWidth)
        .radius(this.lineWidth / 2)
        .fill(this.iconColor)
        .rotate({ angle: -45 })
    }
    .width(this.iconSize)
    .height(this.iconSize)
  }
}

/** 搜索 🔍：圆环 + 45° 手柄 */
@Component
export struct SearchIcon {
  iconSize: number = 18;
  iconColor: string = '#F5F5F5';
  lineWidth: number = 1.8;

  /** 官方顶栏搜索：圆环 d13 + 45° 斜柄自圆边伸出右下，整体墨迹 ≈16×16 居中 */
  build() {
    Stack() {
      Circle()
        .width(this.iconSize * 0.72)
        .height(this.iconSize * 0.72)
        .fillOpacity(0)
        .stroke(this.iconColor)
        .strokeWidth(this.lineWidth)
        .translate({ x: -this.iconSize * 0.1, y: -this.iconSize * 0.1 })
      Rect()
        .width(this.iconSize * 0.3)
        .height(this.lineWidth)
        .radius(this.lineWidth / 2)
        .fill(this.iconColor)
        .rotate({ angle: 45 })
        .translate({ x: this.iconSize * 0.33, y: this.iconSize * 0.33 })
    }
    .width(this.iconSize)
    .height(this.iconSize)
  }
}

/** 附件 ＋：横竖两根短线（加号语义，替代 📎） */
@Component
export struct PlusIcon {
  iconSize: number = 20;
  iconColor: string = '#F5F5F5';
  lineWidth: number = 2;

  build() {
    Stack() {
      Rect()
        .width(this.iconSize * 0.62)
        .height(this.lineWidth)
        .radius(this.lineWidth / 2)
        .fill(this.iconColor)
      Rect()
        .width(this.lineWidth)
        .height(this.iconSize * 0.62)
        .radius(this.lineWidth / 2)
        .fill(this.iconColor)
    }
    .width(this.iconSize)
    .height(this.iconSize)
  }
}

/** 发送纸飞机：经典 send path（实心三角折纸） */
@Component
export struct SendIcon {
  iconSize: number = 18;
  iconColor: string = '#FFFFFF';

  build() {
    Stack() {
      Path()
        .width(this.iconSize)
        .height(this.iconSize)
        .commands('M1.5 2.5 L18.5 9.5 L1.5 16.5 L4.6 9.5 Z')
        .fill(this.iconColor)
    }
    .width(this.iconSize)
    .height(this.iconSize)
  }
}

/** 播放 ▶：实心圆角三角 */
@Component
export struct PlayIcon {
  iconSize: number = 14;
  iconColor: string = '#FFFFFF';

  build() {
    Stack() {
      Path()
        .width(this.iconSize)
        .height(this.iconSize)
        .commands(`M${this.iconSize * 0.28} ${this.iconSize * 0.18} L${this.iconSize * 0.82} ${this.iconSize * 0.5} L${this.iconSize * 0.28} ${this.iconSize * 0.82} Z`)
        .fill(this.iconColor)
    }
    .width(this.iconSize)
    .height(this.iconSize)
  }
}

/** 暂停 ❚❚：两根竖线 */
@Component
export struct PauseIcon {
  iconSize: number = 14;
  iconColor: string = '#FFFFFF';
  lineWidth: number = 2.5;

  build() {
    Row({ space: this.iconSize * 0.18 }) {
      Rect()
        .width(this.lineWidth)
        .height(this.iconSize * 0.62)
        .radius(this.lineWidth / 2)
        .fill(this.iconColor)
      Rect()
        .width(this.lineWidth)
        .height(this.iconSize * 0.62)
        .radius(this.lineWidth / 2)
        .fill(this.iconColor)
    }
    .width(this.iconSize)
    .height(this.iconSize)
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
  }
}

/** 返回 ‹：粗折线箭头（替代 ChatPage 的 '<' 文本字符） */
@Component
export struct BackIcon {
  iconSize: number = 20;
  iconColor: string = '#F5F5F5';
  lineWidth: number = 2.4;

  build() {
    Stack() {
      Path()
        .width(this.iconSize * 0.6)
        .height(this.iconSize)
        .commands(`M${this.iconSize * 0.55} ${this.iconSize * 0.06} L${this.iconSize * 0.1} ${this.iconSize * 0.5} L${this.iconSize * 0.55} ${this.iconSize * 0.94}`)
        .fillOpacity(0)
        .stroke(this.iconColor)
        .strokeWidth(this.lineWidth)
        .strokeLineCap(LineCapStyle.Round)
    }
    .width(this.iconSize)
    .height(this.iconSize)
  }
}

/** 笑脸（官方 input_smile_face 语义）：圆环 + 双眼点 + 弧形嘴 */
@Component
export struct SmileIcon {
  iconSize: number = 22;
  iconColor: string = '#6C7883';
  lineWidth: number = 1.5;

  /** 按官方 composer 笑脸实测轮廓（22×22）：外环 stroke2、方点眼 3×3、下弯嘴弧 10 宽 4 高 */
  build() {
    Stack() {
      Circle()
        .width(this.iconSize - this.lineWidth)
        .height(this.iconSize - this.lineWidth)
        .fillOpacity(0)
        .stroke(this.iconColor)
        .strokeWidth(this.lineWidth)
      Rect()
        .width(this.iconSize * 0.15)
        .height(this.iconSize * 0.15)
        .radius(this.iconSize * 0.03)
        .fill(this.iconColor)
        .translate({ x: -this.iconSize * 0.21, y: -this.iconSize * 0.08 })
      Rect()
        .width(this.iconSize * 0.15)
        .height(this.iconSize * 0.15)
        .radius(this.iconSize * 0.03)
        .fill(this.iconColor)
        .translate({ x: this.iconSize * 0.21, y: -this.iconSize * 0.08 })
      Path()
        .width(this.iconSize * 0.52)
        .height(this.iconSize * 0.13)
        .commands(`M0 0 Q${this.iconSize * 0.26} ${this.iconSize * 0.13} ${this.iconSize * 0.52} 0`)
        .fillOpacity(0)
        .stroke(this.iconColor)
        .strokeWidth(this.lineWidth)
        .strokeLineCap(LineCapStyle.Round)
        .translate({ y: this.iconSize * 0.16 })
    }
    .width(this.iconSize)
    .height(this.iconSize)
  }
}

/** 下箭头 ↓（浮动回底钮；竖线 + 箭头折线） */
@Component
export struct DownIcon {
  iconSize: number = 18;
  iconColor: string = '#F5F5F5';
  lineWidth: number = 2;

  build() {
    Stack() {
      Path()
        .width(this.iconSize * 0.6)
        .height(this.iconSize)
        .commands(`M${this.iconSize * 0.3} ${this.iconSize * 0.08} L${this.iconSize * 0.3} ${this.iconSize * 0.82} M${this.iconSize * 0.08} ${this.iconSize * 0.6} L${this.iconSize * 0.3} ${this.iconSize * 0.86} L${this.iconSize * 0.52} ${this.iconSize * 0.6}`)
        .fillOpacity(0)
        .stroke(this.iconColor)
        .strokeWidth(this.lineWidth)
        .strokeLineCap(LineCapStyle.Round)
    }
    .width(this.iconSize)
    .height(this.iconSize)
  }
}

/** 日历（跳转日期入口；圆角框 + 双耳 + 横线） */
@Component
export struct CalendarIcon {
  iconSize: number = 18;
  iconColor: string = '#6C7883';
  lineWidth: number = 1.8;

  build() {
    Stack() {
      Rect()
        .width(this.iconSize * 0.78)
        .height(this.iconSize * 0.72)
        .radius(3)
        .fillOpacity(0)
        .stroke(this.iconColor)
        .strokeWidth(this.lineWidth)
        .translate({ y: this.iconSize * 0.16 })
      Rect()
        .width(this.iconSize * 0.78)
        .height(this.lineWidth)
        .fill(this.iconColor)
        .translate({ y: this.iconSize * 0.26 })
      Rect()
        .width(this.lineWidth)
        .height(this.iconSize * 0.2)
        .radius(this.lineWidth / 2)
        .fill(this.iconColor)
        .translate({ x: -this.iconSize * 0.22, y: -this.iconSize * 0.38 })
      Rect()
        .width(this.lineWidth)
        .height(this.iconSize * 0.2)
        .radius(this.lineWidth / 2)
        .fill(this.iconColor)
        .translate({ x: this.iconSize * 0.22, y: -this.iconSize * 0.38 })
    }
    .width(this.iconSize)
    .height(this.iconSize)
  }
}

/** 麦克风（录制语音入口；胶囊头 + 支架弧 + 竖杆底座） */
@Component
export struct MicIcon {
  iconSize: number = 20;
  iconColor: string = '#6C7883';
  lineWidth: number = 2;

  /**
   * 官方 composer 麦克风（实测 18×24，纯描边）：胶囊 8×13 圆角 4、支架 U 形 18×9
   * 圆底、竖杆 2×3。支架用 border 三边绘制 —— ArkUI Path 的内置缩放会让描边形状
   * 缩到 0.6 倍且错位（见 M7-Q6），border/rect 这类布局级绘制才是稳定的。
   */
  build() {
    Stack() {
      // 胶囊头
      Rect()
        .width(this.iconSize * 0.4)
        .height(this.iconSize * 0.65)
        .radius(this.iconSize * 0.2)
        .fillOpacity(0)
        .stroke(this.iconColor)
        .strokeWidth(this.lineWidth)
        .translate({ y: -this.iconSize * 0.175 })
      // 支架（U 形：左右 + 圆底）
      Row()
        .width(this.iconSize * 0.9)
        .height(this.iconSize * 0.45)
        .border({
          width: { left: this.lineWidth, right: this.lineWidth, bottom: this.lineWidth },
          color: this.iconColor,
          radius: { bottomLeft: this.iconSize * 0.4, bottomRight: this.iconSize * 0.4 }
        })
        .translate({ y: this.iconSize * 0.2 })
      // 竖杆
      Rect()
        .width(this.lineWidth)
        .height(this.iconSize * 0.15)
        .fill(this.iconColor)
        .translate({ y: this.iconSize * 0.5 })
    }
    .width(this.iconSize * 0.9)
    .height(this.iconSize * 1.2)
  }
}

/** 附件回形针（官方 composer 实测轮廓 19×22）：内外两段 U 形钩，整体逆时针倾斜 40° */
@Component
export struct ClipIcon {
  iconSize: number = 20;
  iconColor: string = '#6C7883';
  lineWidth: number = 1.6;

  build() {
    Stack() {
      Row()
        .width(this.iconSize * 0.46)
        .height(this.iconSize * 1.02)
        .border({
          width: { left: this.lineWidth, right: this.lineWidth, bottom: this.lineWidth },
          color: this.iconColor,
          radius: { bottomLeft: this.iconSize * 0.23, bottomRight: this.iconSize * 0.23 }
        })
        .rotate({ angle: -40 })
      Row()
        .width(this.iconSize * 0.28)
        .height(this.iconSize * 0.74)
        .border({
          width: { left: this.lineWidth, right: this.lineWidth, bottom: this.lineWidth },
          color: this.iconColor,
          radius: { bottomLeft: this.iconSize * 0.14, bottomRight: this.iconSize * 0.14 }
        })
        .rotate({ angle: -40 })
        .translate({ x: this.iconSize * 0.02, y: this.iconSize * 0.1 })
    }
    .width(this.iconSize)
    .height(this.iconSize)
  }
}

/** 语音通话（官方顶栏图标 16×16）：粗描边「手」形——左竖、右下圆弯、右横 */
@Component
export struct PhoneIcon {
  iconSize: number = 18;
  iconColor: string = '#6C7883';

  /**
   * 语音通话（官方顶栏 16×16 听筒）：细「L」形连线（左竖 + 圆角转弯 + 底横）+
   * 两端外扩的喇叭口耳罩，整体呈官方那种「上端朝左上、下端朝右下」的听筒剪影。
   */
  build() {
    Stack() {
      // 细连线（左竖 + 圆角转弯 + 底横）
      Row()
        .width(this.iconSize * 0.66)
        .height(this.iconSize * 0.66)
        .border({
          width: { left: this.iconSize * 0.15, bottom: this.iconSize * 0.15 },
          color: this.iconColor,
          radius: { bottomLeft: this.iconSize * 0.26 }
        })
        .translate({ x: -this.iconSize * 0.09, y: -this.iconSize * 0.08 })
      // 左上耳罩
      Rect()
        .width(this.iconSize * 0.38)
        .height(this.iconSize * 0.26)
        .radius(this.iconSize * 0.13)
        .fill(this.iconColor)
        .rotate({ angle: -25 })
        .translate({ x: -this.iconSize * 0.21, y: -this.iconSize * 0.29 })
      // 右下耳罩
      Rect()
        .width(this.iconSize * 0.38)
        .height(this.iconSize * 0.26)
        .radius(this.iconSize * 0.13)
        .fill(this.iconColor)
        .rotate({ angle: -25 })
        .translate({ x: this.iconSize * 0.21, y: this.iconSize * 0.29 })
    }
    .width(this.iconSize)
    .height(this.iconSize)
  }
}

/** 视频通话（官方顶栏图标 18×16）：圆角机身 + 右侧三角镜头 */
@Component
export struct VideoIcon {
  iconSize: number = 18;
  iconColor: string = '#6C7883';
  lineWidth: number = 1.8;

  /** 视频通话（官方顶栏 18×16）：圆角机身 12×13.4（r3，描边）+ 右侧描边三角镜头 */
  build() {
    Stack() {
      Rect()
        .width(this.iconSize * 0.69)
        .height(this.iconSize * 0.75)
        .radius(this.iconSize * 0.17)
        .fillOpacity(0)
        .stroke(this.iconColor)
        .strokeWidth(this.lineWidth)
        .translate({ x: -this.iconSize * 0.13 })
      Path()
        .width(this.iconSize * 0.29)
        .height(this.iconSize * 0.6)
        .commands('M0 0 L10 2.6 V9.7 L0 12.3 Z')
        .fillOpacity(0)
        .stroke(this.iconColor)
        .strokeWidth(this.lineWidth)
        .translate({ x: this.iconSize * 0.3 })
    }
    .width(this.iconSize)
    .height(this.iconSize * 0.9)
  }
}

/** 更多（官方顶栏图标）：竖排三点，点径 4、间距 6 */
@Component
export struct MoreIcon {
  iconSize: number = 18;
  iconColor: string = '#6C7883';

  build() {
    Stack() {
      Circle()
        .width(this.iconSize * 0.22)
        .height(this.iconSize * 0.22)
        .fill(this.iconColor)
        .translate({ y: -this.iconSize * 0.33 })
      Circle()
        .width(this.iconSize * 0.22)
        .height(this.iconSize * 0.22)
        .fill(this.iconColor)
      Circle()
        .width(this.iconSize * 0.22)
        .height(this.iconSize * 0.22)
        .fill(this.iconColor)
        .translate({ y: this.iconSize * 0.33 })
    }
    .width(this.iconSize)
    .height(this.iconSize)
  }
}
