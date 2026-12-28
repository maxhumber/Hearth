const home = "/calendars/"
const principal = "<d:href>/hearth/</d:href>"
const maxBodyBytes = 65536
const headers = {
  DAV: "1, calendar-access",
  Allow: "OPTIONS, PROPFIND, PROPPATCH, REPORT, GET, HEAD, PUT, DELETE",
}

function status(code, headers) {
  return new Response(null, { status: code, headers })
}

async function readBody(request) {
  const len = Number(request.headers.get("Content-Length") ?? 0)
  if (len > maxBodyBytes) return null
  const text = await request.text()
  if (new TextEncoder().encode(text).byteLength > maxBodyBytes) return null
  return text
}

async function sameSecret(a, b) {
  if (!a || !b) return false
  const enc = new TextEncoder()
  const [ha, hb] = await Promise.all([
    crypto.subtle.digest("SHA-256", enc.encode(a)),
    crypto.subtle.digest("SHA-256", enc.encode(b)),
  ])
  return crypto.subtle.timingSafeEqual(ha, hb)
}

function resource(path, properties) {
  return `<d:response><d:href>${path}</d:href><d:propstat>
    <d:prop>${properties}</d:prop>
    <d:status>HTTP/1.1 200 OK</d:status>
  </d:propstat></d:response>`
}

function multistatus(body) {
  return new Response(`<?xml version="1.0" encoding="utf-8"?>
    <d:multistatus
      xmlns:d="DAV:"
      xmlns:c="urn:ietf:params:xml:ns:caldav"
      xmlns:s="http://calendarserver.org/ns/"
      xmlns:a="http://apple.com/ns/ical/">
      ${body}
    </d:multistatus>`, {
    status: 207,
    headers: { ...headers, "Content-Type": "application/xml; charset=utf-8" },
  })
}

function resourceType(path, calendar) {
  if (calendar) return "<c:calendar/>"
  if (path === "/hearth/") return "<d:principal/>"
  return ""
}

function collection(path, calendar) {
  const type = resourceType(path, calendar)
  const privileges = calendar ? ["read", "write", "bind", "unbind"] : ["read"]
  return resource(path, `
    <d:resourcetype><d:collection/>${type}</d:resourcetype>
    <d:displayname>${calendar ? escapeXML(calendar.display_name) : "Hearth"}</d:displayname>
    <d:current-user-principal>${principal}</d:current-user-principal>
    <d:principal-URL>${principal}</d:principal-URL>
    <d:owner>${principal}</d:owner>
    <c:calendar-home-set><d:href>${home}</d:href></c:calendar-home-set>
    <d:current-user-privilege-set>
      ${privileges.map(name => `<d:privilege><d:${name}/></d:privilege>`).join("")}
    </d:current-user-privilege-set>
    ${calendar ? calendarProperties(calendar) : ""}`)
}

function calendarProperties(properties) {
  const values = []
  if (properties?.revision) values.push(`<s:getctag>${properties.revision}</s:getctag>`)
  if (properties?.color) {
    values.push(`<a:calendar-color symbolic-color="custom">${properties.color}</a:calendar-color>`)
  }
  if (properties?.position) {
    values.push(`<a:calendar-order>${properties.position}</a:calendar-order>`)
  }
  return `${values.join("")}
    <c:supported-calendar-component-set>
      <c:comp name="VTODO"/>
    </c:supported-calendar-component-set>
    <d:supported-report-set>
      <d:supported-report><d:report><c:calendar-query/></d:report></d:supported-report>
      <d:supported-report><d:report><c:calendar-multiget/></d:report></d:supported-report>
    </d:supported-report-set>`
}

async function calendars(db) {
  const { results } = await db.prepare(`
    SELECT name, display_name, revision, color, position FROM calendars
    ORDER BY CAST(position AS INTEGER) NULLS LAST, name
  `).all()
  return results
}

async function discover(request, db, path, calendar) {
  const deep = request.headers.get("Depth") === "1"
  if ((calendar || (deep && path === home)) && await readBody(request) === null) return status(413)
  const rows = [collection(path, calendar)]
  if (deep && path === home) {
    for (const list of await calendars(db)) rows.push(collection(home + list.name + "/", list))
  }
  if (deep && calendar) rows.push(await reminders(db, calendar.name, false))
  return multistatus(rows.join(""))
}

function updateCalendar(db, calendar, color, position) {
  const sql = `
    UPDATE calendars
    SET color = coalesce(?1, color),
        position = coalesce(?2, position),
        revision = revision + 1
    WHERE name = ?3
      AND (
        color IS NOT coalesce(?1, color)
        OR position IS NOT coalesce(?2, position)
      )
  `
  return db.prepare(sql).bind(color ?? null, position ?? null, calendar).run()
}

async function patch(request, db, calendar) {
  const body = await readBody(request)
  if (body === null) return status(413)
  const color = body.match(/calendar-color\b[^>]*>\s*(#[\da-f]{6}(?:[\da-f]{2})?)\s*</i)?.[1]
  const order = body.match(/calendar-order\b[^>]*>\s*(-?\d+)\s*</)?.[1]
  if (!color && !order) return status(403)
  await updateCalendar(db, calendar, color, order)
  const props = []
  if (color) props.push("<a:calendar-color/>")
  if (order) props.push("<a:calendar-order/>")
  return multistatus(resource(home + calendar + "/", props.join("")))
}

async function tag(data, prefix = "") {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(data))
  return '"' + prefix + btoa(String.fromCharCode(...new Uint8Array(digest))) + '"'
}

function escapeXML(data) {
  return data.replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;")
}

async function describe(calendar, { id, data }, includeData) {
  const value = includeData ? `<c:calendar-data>${escapeXML(data)}</c:calendar-data>` : ""
  return resource(home + calendar + "/" + id + ".ics", `
    <d:resourcetype/><d:getetag>${await tag(data)}</d:getetag>
    <d:getcontenttype>text/calendar</d:getcontenttype>
    ${value}`)
}

function calendarPath(path) {
  return path?.match(/^\/calendars\/(?<calendar>[\w-]+)(?:\/(?<id>[\w.-]+)\.ics|\/?)$/)?.groups
}

function selectTasks(db, calendar, ids) {
  const sql = "SELECT id, data FROM reminders WHERE calendar = ?"
  if (!ids) return db.prepare(sql).bind(calendar)
  const filter = " AND id IN (SELECT value FROM json_each(?))"
  return db.prepare(sql + filter).bind(calendar, JSON.stringify(ids))
}

async function reminders(db, calendar, includeData, ids) {
  if (ids?.length === 0) return ""
  const statement = selectTasks(db, calendar, ids)
  const { results } = await statement.all()
  const rows = await Promise.all(results.map(row => describe(calendar, row, includeData)))
  if (ids) {
    const found = new Set(results.map(row => row.id))
    for (const id of ids) {
      if (found.has(id)) continue
      rows.push(`<d:response>
        <d:href>${home}${calendar}/${id}.ics</d:href>
        <d:status>HTTP/1.1 404 Not Found</d:status>
      </d:response>`)
    }
  }
  return rows.join("")
}

function requestedIDs(request, body, calendar) {
  const ids = []
  for (const [, href] of body.matchAll(/<(?:[\w-]+:)?href\b[^>]*>\s*([^<\s]+)\s*</g)) {
    const item = calendarPath(URL.parse(href, request.url)?.pathname)
    if (item?.calendar === calendar && item.id) ids.push(item.id)
  }
  return ids
}

async function report(request, db, calendar) {
  const body = await readBody(request)
  if (body === null) return status(413)
  const includeData = /<([\w-]+:)?calendar-data\b/.test(body)
  const multiget = body.includes("calendar-multiget")
  const ids = multiget ? requestedIDs(request, body, calendar) : undefined
  const rows = await reminders(db, calendar, includeData, ids)
  return multistatus(rows)
}

function validTask(data) {
  if (!/^BEGIN:VCALENDAR\r?\n/.test(data)) return false
  if (!/^BEGIN:VTODO$/m.test(data)) return false
  if (!/^UID:.+$/m.test(data)) return false
  if (!/^END:VTODO$/m.test(data)) return false
  return data.trimEnd().endsWith("END:VCALENDAR")
}

function saveTask(db, { calendar, id, row }, data) {
  if (!row) {
    return db.prepare("INSERT OR IGNORE INTO reminders (calendar, id, data) VALUES (?, ?, ?)")
      .bind(calendar, id, data)
  }
  const sql = `
    UPDATE reminders
    SET data = ?
    WHERE calendar = ?
      AND id = ?
      AND data = ?
  `
  return db.prepare(sql).bind(data, calendar, id, row.data)
}

async function put(request, db, item) {
  const data = await readBody(request)
  if (data === null) return status(413)
  if (!validTask(data)) return status(400)
  const result = await saveTask(db, item, data).run()
  if (!result.meta.changes) return status(412)
  return status(item.row ? 204 : 201, { ETag: await tag(data) })
}

async function remove(db, { calendar, id, row }) {
  const sql = `
    DELETE FROM reminders
    WHERE calendar = ?
      AND id = ?
      AND data = ?
  `
  const result = await db.prepare(sql).bind(calendar, id, row.data).run()
  return status(result.meta.changes ? 204 : 412)
}

async function reminder(request, db, { calendar, id }) {
  const row = await db.prepare("SELECT id, data FROM reminders WHERE calendar = ? AND id = ?")
    .bind(calendar, id).first()
  const item = { calendar, id, row }
  const { method, headers } = request
  const match = headers.get("If-Match")
  const none = headers.get("If-None-Match")
  if (match && !row) return status(412)
  if (match && match !== "*" && match !== await tag(row.data)) return status(412)
  if (method === "PUT" && none === "*" && row) return status(412)
  if (method === "PUT") return put(request, db, item)
  if (!row) return status(404)
  if (method === "DELETE") return remove(db, item)
  if (method === "PROPFIND") return multistatus(await describe(calendar, row, false))
  if (method !== "GET" && method !== "HEAD") return status(405)
  return readReminder(request, row.data)
}

async function readReminder(request, data) {
  const etag = await tag(data)
  const none = request.headers.get("If-None-Match")
  if (none === etag || none === "*") return status(304, { ETag: etag })
  return new Response(request.method === "GET" ? data : null, {
    headers: { "Content-Type": "text/calendar; charset=utf-8", ETag: etag },
  })
}

function icsTime(task, field) {
  const match = task.match(new RegExp(`^${field}(?:;[^:\\r\\n]*)?:(\\d{4})(\\d{2})(\\d{2})T(\\d{2})(\\d{2})(\\d{2})Z?$`, "im"))
  if (!match) return
  const [, y, m, d, H, M, S] = match
  return Math.floor(Date.UTC(+y, +m - 1, +d, +H, +M, +S) / 1000)
}

function listItem(data, cutoff) {
  const unfolded = data.replace(/\r?\n[ \t]/g, "")
  const component = unfolded.split(/^BEGIN:VTODO\r?$/im)[1]
  if (!component) return
  const task = component.split(/^(?:BEGIN:|END:VTODO)/im)[0]
  if (/^STATUS:CANCELLED$/im.test(task)) return
  const summary = task.match(/^SUMMARY(?:;[^:\r\n]*)?:(.*)$/im)?.[1]
  if (!summary) return
  const title = summary
    .replace(/\\([\\,;nN])/g, (_, char) => /[nN]/.test(char) ? " " : char)
    .replace(/\t+/g, " ")
    .trim()
  if (!title) return
  const order = Number(task.match(/^X-APPLE-SORT-ORDER:(\d+)/im)?.[1] ?? Infinity)
  const done = /^STATUS:COMPLETED$/im.test(task)
    || /^COMPLETED[:;]/im.test(task)
    || /^PERCENT-COMPLETE:100$/im.test(task)
  if (!done) return { title, order, doneAt: 0 }
  const doneAt = icsTime(task, "COMPLETED") ?? icsTime(task, "LAST-MODIFIED") ?? icsTime(task, "DTSTAMP")
  if (!doneAt || doneAt < cutoff) return
  return { title, order, doneAt }
}

async function kindleLists(request, env) {
  const auth = request.headers.get("Authorization")
  const bearer = auth?.startsWith("Bearer ") ? auth.slice(7) : ""
  if (!await sameSecret(bearer, env.KINDLE_TOKEN)) return status(401)
  if (request.method !== "GET") return status(405, { Allow: "GET" })
  const lists = await calendars(env.DB)
  const etag = await tag(JSON.stringify(lists), "hearth-")
  const headers = { ETag: etag, "Cache-Control": "private, no-cache" }
  if (request.headers.get("If-None-Match") === etag) return status(304, headers)
  const lines = await listTitles(env.DB)
  const names = lists.map(list => `@${list.name}\t${list.display_name.replace(/[\t\r\n]/g, " ")}`)
  return new Response([etag, ...names, ...lines].join("\n") + "\n", { headers })
}

async function listTitles(db) {
  const { results } = await db.prepare("SELECT calendar, data FROM reminders").all()
  const cutoff = Math.floor(Date.now() / 1000) - 48 * 3600
  const items = []
  for (const row of results) {
    const item = listItem(row.data, cutoff)
    if (item?.title) items.push({ ...item, calendar: row.calendar })
  }
  items.sort((a, b) => {
    if ((a.doneAt > 0) !== (b.doneAt > 0)) return a.doneAt ? 1 : -1
    if (a.doneAt) return b.doneAt - a.doneAt || a.title.localeCompare(b.title)
    return a.order - b.order || a.title.localeCompare(b.title)
  })
  return items.map(item =>
    item.doneAt
      ? `${item.calendar}\tdone:${item.doneAt}\t${item.title}`
      : `${item.calendar}\t${item.title}`
  )
}

async function authorized(request, password) {
  if (!password) return false
  const header = request.headers.get("Authorization")
  if (!header?.startsWith("Basic ")) return false
  try {
    const decoded = atob(header.slice(6))
    const colon = decoded.indexOf(":")
    if (colon < 0) return false
    if (decoded.slice(0, colon).toLowerCase() !== "hearth") return false
    return await sameSecret(decoded.slice(colon + 1), password)
  } catch {
    return false
  }
}

/** @satisfies {ExportedHandler<Env>} */
export default {
  async fetch(request, env) {
    const { method } = request
    const { pathname } = new URL(request.url)
    if (pathname === "/.well-known/caldav") return status(301, { Location: "/" })
    if (pathname === "/lists") return kindleLists(request, env)
    if (method === "OPTIONS") return status(200, headers)
    if (!await authorized(request, env.PASSWORD)) {
      return status(401, { "WWW-Authenticate": 'Basic realm="Hearth"' })
    }
    const item = calendarPath(pathname)
    const calendar = item && await env.DB.prepare("SELECT * FROM calendars WHERE name = ?")
      .bind(item.calendar).first()
    if (item && !calendar) return status(404)
    if (item?.id) return reminder(request, env.DB, item)
    const path = pathname.endsWith("/") ? pathname : pathname + "/"
    if (!calendar && !["/", "/hearth/", home].includes(path)) return status(404)
    if (method === "PROPFIND") return discover(request, env.DB, path, calendar)
    if (calendar && method === "REPORT") return report(request, env.DB, calendar.name)
    if (calendar && method === "PROPPATCH") return patch(request, env.DB, calendar.name)
    return status(405, { Allow: "OPTIONS, PROPFIND, REPORT, PROPPATCH" })
  },
}
