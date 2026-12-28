import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import test from "node:test"
import { parseEnv } from "node:util"

const { PASSWORD: password, KINDLE_TOKEN: token } = parseEnv(
  readFileSync(new URL(".dev.vars", import.meta.url), "utf8"),
)
assert.ok(password, "Set PASSWORD in cloud/.dev.vars")
assert.ok(token, "Set KINDLE_TOKEN in cloud/.dev.vars")

const origin = new URL(process.argv[2] ?? "http://127.0.0.1:8787")
const isLocal = ["127.0.0.1", "localhost"].includes(origin.hostname)
assert.ok(origin.protocol === "https:" || (isLocal && origin.protocol === "http:"), "Use https: for remote hosts")

const caldavAuth = { Authorization: "Basic " + btoa("hearth:" + password) }
const kindleAuth = { Authorization: "Bearer " + token }

function req(method, path, body = null, headers = {}) {
  return fetch(new URL(path, origin), {
    method,
    body,
    redirect: "error",
    headers: { ...caldavAuth, ...headers },
  })
}

function vtodo(uid, title, { status = "NEEDS-ACTION", completed } = {}) {
  const lines = [
    "BEGIN:VCALENDAR",
    "VERSION:2.0",
    "PRODID:-//Hearth//Test//EN",
    "BEGIN:VTODO",
    "UID:" + uid,
    "DTSTAMP:20261201T000000Z",
    "SUMMARY:" + title,
    "STATUS:" + status,
    "X-APPLE-SORT-ORDER:42",
  ]
  if (completed) lines.push("COMPLETED:" + completed)
  lines.push("END:VTODO", "END:VCALENDAR", "")
  return lines.join("\r\n")
}

async function getCtag(list) {
  const xml = `<d:propfind xmlns:d="DAV:" xmlns:s="http://calendarserver.org/ns/">
    <d:prop><s:getctag/></d:prop></d:propfind>`
  const res = await req("PROPFIND", `/calendars/${list}/`, xml, { Depth: "0" })
  assert.equal(res.status, 207)
  const ctag = (await res.text()).match(/<s:getctag>(.+?)<\/s:getctag>/)?.[1]
  assert.ok(ctag, `Missing getctag for ${list}`)
  return ctag
}

async function createReminder(t, list, title) {
  const uid = crypto.randomUUID()
  const path = `/calendars/${list}/${uid}.ics`
  const res = await req("PUT", path, vtodo(uid, title), { "If-None-Match": "*" })
  assert.equal(res.status, 201)
  t.after(() => req("DELETE", path))
  return { uid, path, etag: res.headers.get("etag") }
}

test("auth and discovery", async () => {
  assert.equal((await fetch(new URL("/calendars/groceries/", origin), { method: "PROPFIND" })).status, 401)
  assert.equal((await fetch(new URL("/lists", origin))).status, 401)
  assert.equal((await req("PUT", "/lists", "", kindleAuth)).status, 405)
  assert.equal((await req("PROPFIND", "/calendars/groceries/", null, kindleAuth)).status, 401)
  const home = await req("PROPFIND", "/calendars/", null, { Depth: "1" })
  const xml = await home.text()
  assert.match(xml, /<d:href>\/hearth\/<\/d:href>/)
  assert.match(xml, /<d:displayname>Groceries</)
  assert.match(xml, /<d:displayname>To Do</)
  const snap = await req("GET", "/lists", null, kindleAuth)
  assert.equal(snap.status, 200)
  const lists = await snap.text()
  assert.match(lists, /^@todo\tTo Do$/m)
  assert.match(lists, /^@groceries\tGroceries$/m)
  const cached = await req("GET", "/lists", null, { ...kindleAuth, "If-None-Match": snap.headers.get("etag") })
  assert.equal(cached.status, 304)
  const oversized = await req("PUT", `/calendars/groceries/${crypto.randomUUID()}.ics`, "x".repeat(70000))
  assert.equal(oversized.status, 413)
})

test("list isolation and change tags", async (t) => {
  const gBefore = await getCtag("groceries")
  const tBefore = await getCtag("todo")
  const snap = await req("GET", "/lists", null, kindleAuth)
  const initialEtag = snap.headers.get("etag")
  const tea = await createReminder(t, "groceries", "Tea")
  assert.notEqual(await getCtag("groceries"), gBefore)
  assert.equal(await getCtag("todo"), tBefore)
  assert.equal((await req("GET", `/calendars/todo/${tea.uid}.ics`)).status, 404)
  const gAfter = await getCtag("groceries")
  await createReminder(t, "todo", "Laundry")
  assert.notEqual(await getCtag("todo"), tBefore)
  assert.equal(await getCtag("groceries"), gAfter)
  const refreshed = await req("GET", "/lists", null, { ...kindleAuth, "If-None-Match": initialEtag })
  assert.equal(refreshed.status, 200)
  const body = await refreshed.text()
  assert.match(body, /^groceries\tTea$/m)
  assert.match(body, /^todo\tLaundry$/m)
  assert.ok(!body.includes(tea.uid))
})

test("concurrent edits and stale deletes", async (t) => {
  const { uid, path, etag } = await createReminder(t, "groceries", "Tea")
  assert.equal((await req("PUT", path, vtodo(uid, "Coffee"), { "If-None-Match": "*" })).status, 412)
  const match = { "If-Match": etag }
  const race = await Promise.all(["Green tea", "Black tea"].map(title => req("PUT", path, vtodo(uid, title), match)))
  assert.deepEqual(race.map(r => r.status).sort(), [204, 412])
  assert.equal((await req("DELETE", path, null, match)).status, 412)
  const latest = await req("GET", path)
  const ctagBeforeDelete = await getCtag("groceries")
  assert.equal((await req("DELETE", path, null, { "If-Match": latest.headers.get("etag") })).status, 204)
  assert.equal((await req("GET", path)).status, 404)
  assert.notEqual(await getCtag("groceries"), ctagBeforeDelete)
})

test("reports, completion, and 24h completed items in /lists", async (t) => {
  const { uid, path, etag } = await createReminder(t, "groceries", "Tea")
  const query = await req("REPORT", "/calendars/groceries/", `<c:calendar-query xmlns:c="urn:ietf:params:xml:ns:caldav" xmlns:d="DAV:">
    <d:prop><d:getetag/></d:prop><c:filter><c:comp-filter name="VCALENDAR"><c:comp-filter name="VTODO"/></c:comp-filter></c:filter>
  </c:calendar-query>`)
  const queryXml = await query.text()
  assert.ok(queryXml.includes(path))
  assert.ok(queryXml.includes(etag))
  const oldDone = vtodo(uid, "Tea & coffee", { status: "COMPLETED" })
  const r1 = await req("PUT", path, oldDone, { "If-Match": etag })
  assert.equal(r1.status, 204)
  const multiget = await req("REPORT", "/calendars/groceries/", `<c:calendar-multiget xmlns:c="urn:ietf:params:xml:ns:caldav" xmlns:d="DAV:">
    <d:prop><d:getetag/><c:calendar-data/></d:prop><d:href>${path}</d:href>
  </c:calendar-multiget>`)
  const mgXml = await multiget.text()
  assert.match(mgXml, /STATUS:COMPLETED/)
  assert.match(mgXml, /Tea &amp; coffee/)
  assert.match(mgXml, /X-APPLE-SORT-ORDER:42/)
  const absMultiget = await req("REPORT", "/calendars/groceries/", `<calendar-multiget xmlns="urn:ietf:params:xml:ns:caldav">
    <prop xmlns="DAV:"><getetag/></prop><href xmlns="DAV:">${new URL(path, origin).href}</href>
  </calendar-multiget>`)
  assert.ok((await absMultiget.text()).includes(r1.headers.get("etag")))
  assert.doesNotMatch(await (await req("GET", "/lists", null, kindleAuth)).text(), /Tea & coffee/)
  const nowStamp = new Date().toISOString().replace(/[-:]/g, "").replace(/\.\d+Z$/, "Z")
  const r2 = await req("PUT", path, vtodo(uid, "Tea & coffee", { status: "COMPLETED", completed: nowStamp }), {
    "If-Match": r1.headers.get("etag"),
  })
  assert.equal(r2.status, 204)
  assert.match(await (await req("GET", "/lists", null, kindleAuth)).text(), /^groceries\tdone:\d+\tTea & coffee$/m)
})
