// A printed answer can be a PDF path, a text glyph, or part of a scan.
// Flood the light interior and accept only small, enclosed, regularly shaped regions.
function inspect(data, x, y, limit) {
  const { width, height } = data
  const seen = new Uint8Array(width * height)
  const start = y * width + x
  const isLight = index => {
    const offset = index * 4
    return 0.21 * data.data[offset] + 0.72 * data.data[offset + 1] + 0.07 * data.data[offset + 2] > 138
  }
  if (seen[start] || !isLight(start)) return
  let left = x, right = x, top = y, bottom = y
  const queue = [start]
  seen[start] = 1
  let touchesEdge = false
  for (let head = 0; head < queue.length; head++) {
    const index = queue[head]
    const px = index % width, py = Math.floor(index / width)
    left = Math.min(left, px)
    right = Math.max(right, px)
    top = Math.min(top, py)
    bottom = Math.max(bottom, py)
    if (px === 0 || py === 0 || px === width - 1 || py === height - 1) touchesEdge = true
    if (queue.length > limit) return
    for (const [nx, ny] of [[px - 1, py], [px + 1, py], [px, py - 1], [px, py + 1]]) {
      if (nx < 0 || ny < 0 || nx >= width || ny >= height) continue
      const neighbor = ny * width + nx
      if (seen[neighbor] || !isLight(neighbor)) continue
      seen[neighbor] = 1
      queue.push(neighbor)
    }
  }
  if (touchesEdge || queue.length > limit) return
  const w = right - left + 1, h = bottom - top + 1
  const fill = queue.length / (w * h)
  if (fill < .64 || w / h < .68 || w / h > 1.48) return
  return { x: left, y: top, w, h, circle: fill < .9 }
}

export function printedAnswerAt(canvas, point, pageWidth) {
  if (!canvas.width) return
  const scale = canvas.width / pageWidth
  const radius = Math.ceil(15 * scale)
  const px = Math.round(point.x * scale), py = Math.round(point.y * scale)
  const left = Math.max(0, px - radius), top = Math.max(0, py - radius)
  const w = Math.min(canvas.width - left, radius * 2 + 1)
  const h = Math.min(canvas.height - top, radius * 2 + 1)
  if (w < 4 || h < 4) return
  const pixels = canvas.getContext('2d').getImageData(left, top, w, h)
  const offset = Math.max(1, Math.round(scale))
  for (const [dx, dy] of [[0, 0], [offset, 0], [-offset, 0], [0, offset], [0, -offset]]) {
    const x = px - left + dx, y = py - top + dy
    if (x < 0 || y < 0 || x >= w || y >= h) continue
    const candidate = inspect(pixels, x, y, (19 * scale) ** 2)
    if (!candidate) continue
    const { w: cw, h: ch, circle } = candidate
    if (Math.min(cw, ch) / scale < 4 || Math.max(cw, ch) / scale > 18) continue
    return { x: (left + candidate.x - .4) / scale, y: (top + candidate.y - .4) / scale, w: (cw + .8) / scale, h: (ch + .8) / scale, circle }
  }
}
