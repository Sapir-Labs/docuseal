/**
 * Sapir fork: origin-restricted postMessage bridge between self-hosted Sapir-Labs/docuseal
 * signing pages and allow-listed parent frames (configured via EMBED_FRAME_ANCESTORS).
 *
 * Emits `{ source: 'sapir-docuseal', event: 'completed' | 'declined' | 'resize', ... }`
 * ONLY when framed (`window.parent !== window`) AND a target origin matches the
 * server-emitted `meta[name="sapir-embed-ancestors"]` allow-list. Never uses `'*'`.
 */

function allowedAncestorOrigins () {
  const meta = document.querySelector('meta[name="sapir-embed-ancestors"]')
  if (!meta?.content) return []

  return meta.content
    .split(/[\s,]+/)
    .map((entry) => {
      try {
        return new URL(entry).origin
      } catch {
        return null
      }
    })
    .filter(Boolean)
}

function resolveTargetOrigin () {
  if (typeof window === 'undefined' || window.parent === window) return null

  const allowed = allowedAncestorOrigins()
  if (allowed.length === 0) return null

  if (document.referrer) {
    try {
      const refOrigin = new URL(document.referrer).origin
      if (allowed.includes(refOrigin)) return refOrigin
    } catch {
      // Ignore malformed referrer
    }
  }

  // When Referrer-Policy strips document.referrer and exactly one ancestor origin is configured,
  // post strictly to that single origin (never '*').
  return allowed.length === 1 ? allowed[0] : null
}

export function notifySapirParent (event, payload = {}) {
  const targetOrigin = resolveTargetOrigin()
  if (!targetOrigin) return false

  try {
    window.parent.postMessage(
      { source: 'sapir-docuseal', event, ...payload },
      targetOrigin
    )
    return true
  } catch {
    return false
  }
}

export function emitInitialSapirEmbedEvents () {
  const marker = document.querySelector('[data-sapir-embed-event]')
  if (!marker) return

  const event = marker.getAttribute('data-sapir-embed-event')
  if (!event) return

  const payload = {}
  const submissionId = marker.getAttribute('data-submission-id')
  const submitterSlug = marker.getAttribute('data-submitter-slug')
  const reason = marker.getAttribute('data-decline-reason')

  if (submissionId) payload.submissionId = Number(submissionId) || submissionId
  if (submitterSlug) payload.submitterSlug = submitterSlug
  if (reason) payload.reason = reason

  notifySapirParent(event, payload)
}

export function startSapirResizeObserver () {
  if (!resolveTargetOrigin() || typeof ResizeObserver === 'undefined') return

  let lastHeight = 0
  let rafId = null

  const publishHeight = () => {
    rafId = null
    const bodyHeight = document.body?.scrollHeight || 0
    const docHeight = document.documentElement?.scrollHeight || 0
    const nextHeight = Math.max(bodyHeight, docHeight)

    if (nextHeight > 0 && Math.abs(nextHeight - lastHeight) >= 12) {
      lastHeight = nextHeight
      notifySapirParent('resize', { height: nextHeight })
    }
  }

  const schedule = () => {
    if (rafId !== null) return
    rafId = window.requestAnimationFrame(publishHeight)
  }

  const observer = new ResizeObserver(schedule)
  if (document.body) observer.observe(document.body)
  schedule()
}
