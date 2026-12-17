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
  /** theme revision (F20): rebuild colors when dark/light toggles */
  @StorageProp('uiThemeRev') private themeRev: number = 0;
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


/** 附件 ＋：横竖两根短线（加号语义，替代 📎） */
@Component
export struct PlusIcon {
  /** theme revision (F20): rebuild colors when dark/light toggles */
  @StorageProp('uiThemeRev') private themeRev: number = 0;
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
  /** theme revision (F20): rebuild colors when dark/light toggles */
  @StorageProp('uiThemeRev') private themeRev: number = 0;
  iconSize: number = 18;
  iconColor: string = '#FFFFFF';

  build() {
    Stack() {
      // 官方 20×20 纸飞机轮廓，按 iconSize 等比换算成 vp 多边形（Path 单位不可靠，见文件头教训）
      Polygon({ width: this.iconSize, height: this.iconSize })
        .points([
          [this.iconSize * 0.075, this.iconSize * 0.125],
          [this.iconSize * 0.925, this.iconSize * 0.475],
          [this.iconSize * 0.075, this.iconSize * 0.825],
          [this.iconSize * 0.23, this.iconSize * 0.475]
        ])
        .fill(this.iconColor)
    }
    .width(this.iconSize)
    .height(this.iconSize)
  }
}

/**
 * 播放 ▶：官方精确墨迹（左竖边、右尖点 13.5×16，画布 14×17）。
 * 实测教训：Path commands 渲染墨迹仅为声明尺寸的约 2/3（单位语义与 vp 不一致），
 * 图标几何一律用 Polygon points / Rect / Circle（vp），不用 Path。
 * iconSize 为等比缩放视觉宽（默认 14 = 1×官方）。
 */
@Component
export struct PlayIcon {
  /** theme revision (F20): rebuild colors when dark/light toggles */
  @StorageProp('uiThemeRev') private themeRev: number = 0;
  iconSize: number = 14;
  iconColor: string = '#FFFFFF';

  build() {
    Stack() {
      Polygon({ width: 14, height: 17 })
        .points([[0, 0], [13.5, 8], [0, 16]])
        .fill(this.iconColor)
    }
    .width(14)
    .height(17)
    .scale({ x: this.iconSize / 14, y: this.iconSize / 14 })
  }
}

/** 暂停 ❚❚：官方精确墨迹（两根 5×16 竖条、间隙 4，整体 14×16）；iconSize 等比缩放（默认 14 = 1×官方） */
@Component
export struct PauseIcon {
  /** theme revision (F20): rebuild colors when dark/light toggles */
  @StorageProp('uiThemeRev') private themeRev: number = 0;
  iconSize: number = 14;
  iconColor: string = '#FFFFFF';

  build() {
    Row({ space: 4 }) {
      Rect()
        .width(5)
        .height(16)
        .radius(1)
        .fill(this.iconColor)
      Rect()
        .width(5)
        .height(16)
        .radius(1)
        .fill(this.iconColor)
    }
    .width(14)
    .height(16)
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
    .scale({ x: this.iconSize / 14, y: this.iconSize / 14 })
  }
}

/** 返回 ‹：粗折线箭头（替代 ChatPage 的 '<' 文本字符） */
@Component
export struct BackIcon {
  /** theme revision (F20): rebuild colors when dark/light toggles */
  @StorageProp('uiThemeRev') private themeRev: number = 0;
  iconSize: number = 20;
  iconColor: string = '#F5F5F5';
  lineWidth: number = 2.4;

  build() {
    Stack() {
      Polyline({ width: this.iconSize, height: this.iconSize })
        .points([
          [this.iconSize * 0.55, this.iconSize * 0.06],
          [this.iconSize * 0.1, this.iconSize * 0.5],
          [this.iconSize * 0.55, this.iconSize * 0.94]
        ])
        .fillOpacity(0)
        .stroke(this.iconColor)
        .strokeWidth(this.lineWidth)
        .strokeLineCap(LineCapStyle.Round)
        .strokeLineJoin(LineJoinStyle.Round)
    }
    .width(this.iconSize)
    .height(this.iconSize)
  }
}


/** 下箭头 ↓（浮动回底钮；竖线 + 箭头折线） */
@Component
export struct DownIcon {
  /** theme revision (F20): rebuild colors when dark/light toggles */
  @StorageProp('uiThemeRev') private themeRev: number = 0;
  iconSize: number = 18;
  iconColor: string = '#F5F5F5';
  lineWidth: number = 2;

  build() {
    Stack() {
      // 竖线
      Polyline({ width: this.iconSize, height: this.iconSize })
        .points([
          [this.iconSize * 0.3, this.iconSize * 0.08],
          [this.iconSize * 0.3, this.iconSize * 0.84]
        ])
        .fillOpacity(0)
        .stroke(this.iconColor)
        .strokeWidth(this.lineWidth)
        .strokeLineCap(LineCapStyle.Round)
      // 箭头折线
      Polyline({ width: this.iconSize, height: this.iconSize })
        .points([
          [this.iconSize * 0.08, this.iconSize * 0.6],
          [this.iconSize * 0.3, this.iconSize * 0.86],
          [this.iconSize * 0.52, this.iconSize * 0.6]
        ])
        .fillOpacity(0)
        .stroke(this.iconColor)
        .strokeWidth(this.lineWidth)
        .strokeLineCap(LineCapStyle.Round)
        .strokeLineJoin(LineJoinStyle.Round)
    }
    .width(this.iconSize)
    .height(this.iconSize)
  }
}

/** 日历（跳转日期入口；圆角框 + 双耳 + 横线） */
@Component
export struct CalendarIcon {
  /** theme revision (F20): rebuild colors when dark/light toggles */
  @StorageProp('uiThemeRev') private themeRev: number = 0;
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





/** 更多（官方顶栏图标）：竖排三点，点径 4、间距 6 */
@Component
export struct MoreIcon {
  /** theme revision (F20): rebuild colors when dark/light toggles */
  @StorageProp('uiThemeRev') private themeRev: number = 0;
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


/**
 * 系统符号图标（HM Symbol，API 12+）：优先用系统符号库，而不是手绘 Path/Rect。
 * 系统符号有统一的光学重心与描边宽度，天然对齐、观感也贴近官方客户端。
 * 用法：SymbolIcon({ symbol: $r('sys.symbol.magnifyingglass'), iconSize: 18, iconColor: '#6C7883' })
 */
@Component
export struct SymbolIcon {
  /** theme revision (F20): rebuild colors when dark/light toggles */
  @StorageProp('uiThemeRev') private themeRev: number = 0;
  symbol: Resource = $r('sys.symbol.magnifyingglass');
  iconSize: number = 18;
  iconColor: string = '#6C7883';

  build() {
    SymbolGlyph(this.symbol)
      .fontSize(this.iconSize)
      .fontColor([this.iconColor])
  }
}
