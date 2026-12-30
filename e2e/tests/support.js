import {randomUUID} from "node:crypto"
import net from "node:net"
import {expect} from "@playwright/test"

const APP_PORT = 4100

export async function open(page, path) {
  await page.goto(path)
  await page.waitForSelector("[data-phx-main].phx-connected")
}

// Registers and logs in through the pages, with the link from the development mailbox.
// Returns a page in its own browser session.
export async function newUser(browser, options = {}) {
  const context = await browser.newContext(options)
  const page = await context.newPage()
  const email = `${randomUUID()}@example.com`

  await open(page, "/users/register")
  await page.getByLabel("Email").fill(email)
  await page.getByRole("button", {name: "Create an account"}).click()

  let path
  await expect(async () => {
    const {data} = await (await page.request.get("/dev/mailbox/json")).json()
    const mail = data.find(mail => JSON.stringify(mail.to).includes(email))
    path = mail.text_body.match(/\/users\/log-in\/\S+/)[0]
  }).toPass()

  await open(page, path)
  await page.getByRole("button", {name: "Confirm and stay logged in"}).click()
  await expect(page.getByRole("link", {name: "Log out"})).toBeVisible()
  return page
}

// Creates and publishes an auction through the pages. Returns its path.
export async function sell(browser, {seconds = 600, title = "Vintage camera"} = {}) {
  const seller = await newUser(browser)
  await open(seller, "/auctions/new")
  await seller.getByLabel("Title").fill(title)
  await seller.getByLabel("Description").fill("Works.\nWith its case.")
  await seller.getByLabel("Starting price").fill("10")
  await seller.getByLabel("Minimum raise").fill("1")
  await seller.getByLabel("Runs for").fill(String(seconds))
  await seller.getByLabel("Unit").selectOption("seconds")
  await seller.getByRole("button", {name: "Save draft"}).click()
  await seller.getByRole("button", {name: "Publish"}).click()
  await expect(seller.getByText("Your auction is live.")).toBeVisible()
  return new URL(seller.url()).pathname
}

export const bidMinimum = page => page.locator("#bid-minimum").click()

export const expectPrice = (page, price, options) =>
  expect(page.locator("#price")).toContainText(price, options)

export const expectStanding = (page, text, options) =>
  expect(page.locator("#standing")).toContainText(text, options)

export async function secondsLeft(page) {
  const text = await page.locator("#countdown").textContent()
  const match = text.trim().match(/^(?:(\d+):)?(\d+):(\d\d)$/)
  if (!match) throw new Error(`not a countdown: ${text}`)
  const [, hours = 0, minutes, seconds] = match
  return Number(hours) * 3600 + Number(minutes) * 60 + Number(seconds)
}

// Forwards connections to the app until it is cut, like a network cable.
export async function cable() {
  const sockets = new Set()
  let connected = true

  const server = net.createServer(browser => {
    if (!connected) return browser.destroy()
    const app = net.connect(APP_PORT, "localhost")
    for (const [from, to] of [[browser, app], [app, browser]]) {
      sockets.add(from)
      from.pipe(to)
      from.on("error", () => to.destroy())
      from.on("close", () => { sockets.delete(from); to.destroy() })
    }
  })
  await new Promise(resolve => server.listen(0, "localhost", resolve))

  return {
    baseURL: `http://localhost:${server.address().port}`,
    cut() { connected = false; for (const socket of sockets) socket.destroy() },
    repair() { connected = true },
    close() { this.cut(); server.close() },
  }
}
