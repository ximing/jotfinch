// Kept at the same optical size as Jotfinch's native Android toolbar.
export const ADD = 'M12 3V21M3 12H21'
export const PANEL = 'M3 5H21M3 12H12M3 19H21M17 10L20 12L17 14Z'
export const CLOSE = 'M5 5L19 19M19 5L5 19'
export const DOTS = 'M6 6H6.1M18 6H18.1M6 18H6.1M18 18H18.1'
export const NOTES = 'M6 2H18Q20 2 20 4V20Q20 22 18 22H6Q4 22 4 20V4Q4 2 6 2ZM8 7H16M8 12H16M8 17H13'
export const PIN = 'M7 3H17M8 3L7 12L4 15V16H20V15L17 12L16 3M12 16V22'
export const TRASH = 'M3 6H21M9 6V5A3 3 0 0 1 15 5V6M5 8L6 20Q6 22 8 22H16Q18 22 18 20L19 8M10 10V18M14 10V18'
export const FOLDER = 'M2 6Q2 4 4 4H9L12 8H20Q22 8 22 10V18Q22 20 20 20H4Q2 20 2 18ZM10 5H17Q20 5 20 8'
export const CIRCLE = 'M2 12A10 10 0 1 1 22 12A10 10 0 1 1 2 12Z'
export const CHECK = 'M7 12L11 16L17 9'

// A builder argument is captured on first render. Read changing colors and
// symbols inside the draw callback so ArkUI can track their state dependencies.
type GlyphValue = string | (() => string)

function resolve(value: GlyphValue): string {
  return typeof value === 'string' ? value : value()
}

@Builder
export function glyph(path: GlyphValue, ink: GlyphValue, size: number = 22) {
  Shape() {
    Path().commands(resolve(path)).fill(Color.Transparent).stroke(resolve(ink))
      .strokeWidth(resolve(path) === DOTS ? '3.5px' : '1.8px')
      .strokeLineCap(LineCapStyle.Round).strokeLineJoin(LineJoinStyle.Round)
  }.width(size).height(size).viewPort({ x: 0, y: 0, width: '24px', height: '24px' })
}
