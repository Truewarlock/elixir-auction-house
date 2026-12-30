import {expect, test} from "@playwright/test"
import {bidMinimum, cable, expectPrice, expectStanding, newUser, open, secondsLeft, sell} from "./support.js"

async function twoBidders(browser, path, options) {
  const [anna, ben] = await Promise.all([newUser(browser, options), newUser(browser)])
  await Promise.all([open(anna, path), open(ben, path)])
  return [anna, ben]
}

test("two users bid against each other until a 60-second auction closes", async ({browser}) => {
  test.setTimeout(150_000)
  // Signed up first, so that the 60 seconds are spent on bidding.
  const [anna, ben] = await Promise.all([newUser(browser), newUser(browser)])
  const path = await sell(browser, {seconds: 60})
  await Promise.all([open(anna, path), open(ben, path)])

  await bidMinimum(anna)
  await expectPrice(ben, "€10.00")
  await expectStanding(anna, "Leading")

  await ben.locator("#bid-amount").fill("12,50")
  await ben.locator("#bid-more").click()
  await expectPrice(anna, "€12.50")
  await expectStanding(anna, "Outbid")
  await expect(anna.locator("#bids")).toContainText("Bidder 2")

  // A bid with less than 30 seconds left gives both of them 30 seconds again.
  await expect.poll(() => secondsLeft(anna), {timeout: 60_000}).toBeLessThan(20)
  await bidMinimum(anna)
  await expectPrice(ben, "€13.50")
  for (const page of [anna, ben]) expect(await secondsLeft(page)).toBeGreaterThan(25)

  await expectStanding(anna, "Won", {timeout: 45_000})
  await expectStanding(ben, "Lost")
  for (const page of [anna, ben]) {
    await expectPrice(page, "€13.50")
    await expect(page.locator("#bidding")).toHaveCount(0)
  }
})

test("after a crash the price is still correct and bidding continues", async ({browser}) => {
  const [anna, ben] = await twoBidders(browser, await sell(browser))
  await bidMinimum(anna)
  await expectPrice(ben, "€10.00")

  await ben.getByRole("button", {name: "Crash this auction"}).click()
  await expect(ben.getByText("The auction process was killed.")).toBeVisible()
  await expectPrice(ben, "€10.00")

  await bidMinimum(ben)
  await expectStanding(ben, "Leading")
  await expectPrice(anna, "€11.00")

  await anna.reload()
  await expectPrice(anna, "€11.00")
  await expect(anna.locator("#bids li")).toHaveCount(2)
})

test("a browser that was disconnected shows the current price again", async ({browser}) => {
  const network = await cable()
  const path = await sell(browser)
  const [anna, ben] = await twoBidders(browser, path, {baseURL: network.baseURL})
  await bidMinimum(anna)
  await expectPrice(ben, "€10.00")

  network.cut()
  await expect(anna.locator("#client-error")).toBeVisible()
  await bidMinimum(ben)
  await expectStanding(ben, "Leading")
  await expectPrice(anna, "€10.00")

  network.repair()
  await expectPrice(anna, "€11.00", {timeout: 30_000})
  await expectStanding(anna, "Outbid")
  await bidMinimum(anna)
  await expectPrice(ben, "€12.00")
  network.close()
})

test("the countdown is correct on a device whose clock is an hour off", async ({browser}) => {
  const path = await sell(browser, {seconds: 7200})

  const pages = await Promise.all([0, 1, -1].map(async hours => {
    const page = await (await browser.newContext()).newPage()
    await page.addInitScript(offset => {
      const RealDate = Date
      const now = () => RealDate.now() + offset
      window.Date = class extends RealDate {
        constructor(...args) { args.length ? super(...args) : super(now()) }
        static now() { return now() }
      }
    }, hours * 3_600_000)
    await open(page, path)
    // Make sure the browser really has the wrong time.
    const difference = await page.evaluate(() => Date.now()) - Date.now()
    expect(Math.abs(difference - hours * 3_600_000)).toBeLessThan(60_000)
    return page
  }))

  const [right, ahead, behind] = await Promise.all(pages.map(secondsLeft))
  expect(right).toBeGreaterThan(7000)
  expect(right).toBeLessThanOrEqual(7200)
  // Read at almost the same moment.
  for (const wrong of [ahead, behind]) expect(Math.abs(wrong - right)).toBeLessThanOrEqual(2)
})
