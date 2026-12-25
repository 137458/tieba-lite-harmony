// 色彩对比度与自适应可读强调色工具（WCAG 2.1）
// 用于解决自定义主题色（如高级黑/少女粉/星空紫/头像动态取色）在亮/暗评论区卡片上
// 作为文字色（作者名、@提及、超链接、查看回复按钮）时对比度不足甚至不可读的问题。
// 所有函数均为纯函数，无 UI/系统依赖，便于单元测试验证。

/** 亮色评论容器背景基准色（对应 base/color.json comment_surface） */
export const LIGHT_COMMENT_SURFACE_HEX: string = '#F5F7FA';
/** 暗色评论容器背景基准色（对应 dark/color.json comment_surface） */
export const DARK_COMMENT_SURFACE_HEX: string = '#22252C';
/** WCAG AA 正文最小对比度目标 */
export const WCAG_AA_MIN_CONTRAST: number = 4.5;

/** RGB 颜色值（各通道 0..255） */
export class RgbColor {
  r: number;
  g: number;
  b: number;

  constructor(r: number, g: number, b: number) {
    this.r = r;
    this.g = g;
    this.b = b;
  }
}

/** HSL 颜色值（h: 0..360, s: 0..1, l: 0..1） */
class HslColor {
  h: number;
  s: number;
  l: number;

  constructor(h: number, s: number, l: number) {
    this.h = h;
    this.s = s;
    this.l = l;
  }
}

/**
 * 解析 #RRGGBB 或 #AARRGGBB 十六进制颜色，失败返回 null
 */
export function parseHexColor(hex: string): RgbColor | null {
  if (!hex || hex.length === 0) {
    return null;
  }
  const clean: string = hex.startsWith('#') ? hex.substring(1) : hex;
  let rgbHex: string = '';
  if (clean.length === 6) {
    rgbHex = clean;
  } else if (clean.length === 8) {
    rgbHex = clean.substring(2);
  } else {
    return null;
  }
  if (!/^[0-9a-fA-F]{6}$/.test(rgbHex)) {
    return null;
  }
  const r: number = parseInt(rgbHex.substring(0, 2), 16);
  const g: number = parseInt(rgbHex.substring(2, 4), 16);
  const b: number = parseInt(rgbHex.substring(4, 6), 16);
  return new RgbColor(r, g, b);
}

/**
 * 将 RGB 格式化为大写 #RRGGBB
 */
export function rgbToHex(rgb: RgbColor): string {
  const clamp = (v: number): number => Math.max(0, Math.min(255, Math.round(v)));
  const rHex: string = clamp(rgb.r).toString(16).padStart(2, '0');
  const gHex: string = clamp(rgb.g).toString(16).padStart(2, '0');
  const bHex: string = clamp(rgb.b).toString(16).padStart(2, '0');
  return `#${rHex}${gHex}${bHex}`.toUpperCase();
}

/**
 * sRGB 单通道线性化（WCAG 2.1 定义）
 */
function linearizeChannel(channel: number): number {
  const s: number = channel / 255;
  return s <= 0.03928 ? s / 12.92 : Math.pow((s + 0.055) / 1.055, 2.4);
}

/**
 * 计算颜色的 WCAG 2.1 相对亮度（0..1）
 */
export function relativeLuminance(rgb: RgbColor): number {
  return 0.2126 * linearizeChannel(rgb.r)
    + 0.7152 * linearizeChannel(rgb.g)
    + 0.0722 * linearizeChannel(rgb.b);
}

/**
 * 计算两个 #RRGGBB 颜色之间的 WCAG 对比度（1..21），无效颜色返回 1
 */
export function contrastRatio(hexA: string, hexB: string): number {
  const rgbA: RgbColor | null = parseHexColor(hexA);
  const rgbB: RgbColor | null = parseHexColor(hexB);
  if (rgbA === null || rgbB === null) {
    return 1;
  }
  const lumA: number = relativeLuminance(rgbA);
  const lumB: number = relativeLuminance(rgbB);
  const lighter: number = Math.max(lumA, lumB);
  const darker: number = Math.min(lumA, lumB);
  return (lighter + 0.05) / (darker + 0.05);
}

function rgbToHsl(rgb: RgbColor): HslColor {
  const r: number = rgb.r / 255;
  const g: number = rgb.g / 255;
  const b: number = rgb.b / 255;
  const maxVal: number = Math.max(r, g, b);
  const minVal: number = Math.min(r, g, b);
  const l: number = (maxVal + minVal) / 2;
  const d: number = maxVal - minVal;
  if (d === 0) {
    return new HslColor(0, 0, l);
  }
  const s: number = l > 0.5 ? d / (2 - maxVal - minVal) : d / (maxVal + minVal);
  let h: number = 0;
  if (maxVal === r) {
    h = ((g - b) / d + (g < b ? 6 : 0)) * 60;
  } else if (maxVal === g) {
    h = ((b - r) / d + 2) * 60;
  } else {
    h = ((r - g) / d + 4) * 60;
  }
  return new HslColor(h, s, l);
}

function hueToRgb(p: number, q: number, tInput: number): number {
  let t: number = tInput;
  if (t < 0) t += 1;
  if (t > 1) t -= 1;
  if (t < 1 / 6) return p + (q - p) * 6 * t;
  if (t < 1 / 2) return q;
  if (t < 2 / 3) return p + (q - p) * (2 / 3 - t) * 6;
  return p;
}

function hslToRgb(hsl: HslColor): RgbColor {
  if (hsl.s === 0) {
    const v: number = Math.round(hsl.l * 255);
    return new RgbColor(v, v, v);
  }
  const q: number = hsl.l < 0.5 ? hsl.l * (1 + hsl.s) : hsl.l + hsl.s - hsl.l * hsl.s;
  const p: number = 2 * hsl.l - q;
  const hNorm: number = hsl.h / 360;
  const r: number = hueToRgb(p, q, hNorm + 1 / 3) * 255;
  const g: number = hueToRgb(p, q, hNorm) * 255;
  const b: number = hueToRgb(p, q, hNorm - 1 / 3) * 255;
  return new RgbColor(r, g, b);
}

/**
 * 为指定主题主色计算在当前浅色/深色评论底色下可读的文字强调色。
 * 保持色相不变，仅沿亮度轴做最小幅度调整（亮底加深、暗底提亮）直至对比度 >= minRatio。
 * 针对无彩色系（如高级黑 #000000 或浅灰）在深色下自动翻转为高可读柔和浅灰 #D5DAE3。
 *
 * @param primaryHex 主题主色 (#RRGGBB)
 * @param isDarkMode 是否深色模式
 * @param minRatio 最低对比度（默认 WCAG AA 4.5）
 * @returns 可直接用于 fontColor 的 #RRGGBB 颜色字符串
 */
export function ensureAccessibleAccentColor(
  primaryHex: string,
  isDarkMode: boolean,
  minRatio: number = WCAG_AA_MIN_CONTRAST
): string {
  const fallback: string = isDarkMode ? '#7EA9F4' : '#3462C9';
  const parsed: RgbColor | null = parseHexColor(primaryHex);
  if (parsed === null) {
    return fallback;
  }

  const surfaceHex: string = isDarkMode ? DARK_COMMENT_SURFACE_HEX : LIGHT_COMMENT_SURFACE_HEX;
  const normalizedHex: string = rgbToHex(parsed);

  // 已满足对比度要求且非暗色过饱和/极端值时直接返回
  if (contrastRatio(normalizedHex, surfaceHex) >= minRatio) {
    return normalizedHex;
  }

  const hsl: HslColor = rgbToHsl(parsed);
  // 无彩色/极低饱和度（如高级黑 #000000 或纯白动态取色）在暗色下直接映射为舒适浅灰
  if (hsl.s < 0.08) {
    return isDarkMode ? '#D5DAE3' : '#2A2F3A';
  }

  // 暗色模式下适度控制过高饱和度避免荧光刺眼，亮色模式下适度保持清晰度
  const targetSat: number = isDarkMode ? Math.min(hsl.s, 0.78) : Math.min(Math.max(hsl.s, 0.45), 0.85);

  // 二分查找最接近原亮度且满足对比度目标的亮度值
  let low: number = isDarkMode ? hsl.l : 0.08;
  let high: number = isDarkMode ? 0.92 : hsl.l;
  let bestHex: string = fallback;
  let found: boolean = false;

  for (let i: number = 0; i < 18; i++) {
    const mid: number = (low + high) / 2;
    const candidateHex: string = rgbToHex(hslToRgb(new HslColor(hsl.h, targetSat, mid)));
    const ratio: number = contrastRatio(candidateHex, surfaceHex);
    if (ratio >= minRatio) {
      bestHex = candidateHex;
      found = true;
      // 尽量贴近原主题色亮度：暗色往低逼近，亮色往高逼近
      if (isDarkMode) {
        high = mid;
      } else {
        low = mid;
      }
    } else {
      if (isDarkMode) {
        low = mid;
      } else {
        high = mid;
      }
    }
  }

  return found ? bestHex : fallback;
}

/**
 * 基于可读强调色生成用于胶囊徽章（如"楼主"标签）的柔和半透明底色
 * 亮色模式 12% 透明 (#1F)，暗色模式 20% 透明 (#33) 以增强深底层次
 */
export function buildBadgeBackground(accentHex: string, isDarkMode: boolean): string {
  const parsed: RgbColor | null = parseHexColor(accentHex);
  if (parsed === null) {
    return isDarkMode ? '#337EA9F4' : '#1F3462C9';
  }
  const rgbBody: string = rgbToHex(parsed).substring(1);
  const alphaPrefix: string = isDarkMode ? '33' : '1F';
  return `#${alphaPrefix}${rgbBody}`;
}
