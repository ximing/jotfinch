// Rectangles are in display pixels until projected into the content area.
export interface Rect {
  left: number
  top: number
  width: number
  height: number
}

export class Hinge {
  x: number = 0
  y: number = 0
  width: number = 0
  height: number = 0
}

export function projectHinge(content: Rect, creases: Rect[], density: number): Hinge {
  const hinge = new Hinge()
  let best = 0
  for (const r of creases) {
    const vertical = r.height > r.width
    const x = r.left - content.left
    const y = r.top - content.top
    const before = vertical ? x : y
    const after = vertical ? content.width - x - r.width : content.height - y - r.height
    // A split-screen window can be entirely on one side of the hinge.
    if (vertical ? (y >= content.height || y + r.height <= 0) : (x >= content.width || x + r.width <= 0)) {
      continue
    }
    const score = Math.min(before, after)
    if (score <= best) continue
    best = score
    hinge.x = vertical ? x / density : 0
    hinge.width = vertical ? Math.max(1, r.width / density) : 0
    hinge.y = vertical ? 0 : y / density
    hinge.height = vertical ? 0 : Math.max(1, r.height / density)
  }
  return hinge
}
