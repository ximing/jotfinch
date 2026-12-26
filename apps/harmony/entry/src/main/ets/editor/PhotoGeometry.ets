export interface PhotoFrame {
  scale: number
  x: number
  y: number
}

export function initialPhoto(): PhotoFrame {
  return { scale: 1, x: 0, y: 0 }
}

export class PhotoGeometry {
  width: number = 0
  height: number = 0
  imageWidth: number = 0
  imageHeight: number = 0

  move(scale: number, x: number, y: number): PhotoFrame {
    const zoom = Math.min(8, Math.max(1, scale))
    const w = this.imageWidth || this.width
    const h = this.imageHeight || this.height
    const fit = w > 0 && h > 0 ? Math.min(this.width / w, this.height / h) : 0
    const dx = Math.max(0, (w * fit * zoom - this.width) / 2)
    const dy = Math.max(0, (h * fit * zoom - this.height) / 2)
    return {
      scale: zoom,
      x: dx ? Math.max(-dx, Math.min(dx, x)) : 0,
      y: dy ? Math.max(-dy, Math.min(dy, y)) : 0
    }
  }

  zoom(from: PhotoFrame, scale: number, focusX: number, focusY: number): PhotoFrame {
    const next = Math.min(8, Math.max(1, scale))
    const shift = 1 - next / from.scale
    return this.move(next, from.x + (focusX - this.width / 2 - from.x) * shift,
      from.y + (focusY - this.height / 2 - from.y) * shift)
  }

  step(from: PhotoFrame, increase: boolean): PhotoFrame {
    return this.zoom(from, from.scale * (increase ? 1.6 : 0.65), this.width / 2, this.height / 2)
  }

  doubleTap(from: PhotoFrame, x: number, y: number): PhotoFrame {
    return this.zoom(from, from.scale > 1.1 ? 1 : 2.75, x, y)
  }
}
