import AxeBuilder from "@axe-core/playwright"
import {expect, test} from "@playwright/test"
import {bidMinimum, expectPrice, expectStanding, newUser, open, sell} from "./support.js"

async function tabTo(page, selector) {
  for (let i = 0; i < 40; i++) {
    await page.keyboard.press("Tab")
    if (await page.locator(selector).evaluate(el => el === document.activeElement)) return
  }
  throw new Error(`${selector} can't be reached with the Tab key`)
}

async function expectAccessible(page, name) {
  const {violations} = await new AxeBuilder({page}).analyze()
  const severe = violations
    .filter(({impact}) => impact === "serious" || impact === "critical")
    .map(({id, nodes}) => `${id}: ${nodes.map(node => node.target.join(" ")).join(", ")}`)
  expect(severe, name).toEqual([])
}

test("bids can be placed with only the keyboard", async ({browser}) => {
  const path = await sell(browser)
  const [anna, ben] = await Promise.all([newUser(browser), newUser(browser)])
  await Promise.all([open(anna, path), open(ben, path)])

  await tabTo(anna, "#bid-minimum")
  await anna.keyboard.press("Enter")
  await expect(anna.locator("#bid-status")).toContainText("Your bid of €10.00 was accepted.")

  // The form was disabled while leading. The focus is back once it can be used again.
  await bidMinimum(ben)
  await expectStanding(anna, "Outbid")
  await expect(anna.locator("#bid-minimum")).toBeFocused()

  await tabTo(anna, "#bid-amount")
  await anna.keyboard.type("25,5")
  await anna.keyboard.press("Enter")
  await expect(anna.locator("#bid-status")).toContainText("Your bid of €25.50 was accepted.")
  await expectPrice(ben, "€25.50")
  await expect(anna.locator("#bid-amount")).toHaveValue("")
})

for (const colorScheme of ["light", "dark"]) {
  test(`axe finds no serious problems in the ${colorScheme} theme`, async ({browser}) => {
    const path = await sell(browser)
    const guest = await (await browser.newContext({colorScheme})).newPage()
    for (const page of ["/", path, "/help", "/users/register", "/users/log-in"]) {
      await guest.goto(page)
      await expect(guest.locator("html")).toHaveAttribute("data-theme", colorScheme)
      await expectAccessible(guest, page)
    }

    const [anna, ben] = await Promise.all([newUser(browser, {colorScheme}), newUser(browser)])
    await Promise.all([open(anna, path), open(ben, path)])
    await expectAccessible(anna, "before bidding")
    await bidMinimum(anna)
    await expectStanding(anna, "Leading")
    await expectAccessible(anna, "leading")
    await bidMinimum(ben)
    await expectStanding(anna, "Outbid")
    await anna.locator("#bid-amount").fill("1")
    await anna.locator("#bid-more").click()
    await expect(anna.locator("#bid-status")).toContainText("minimum bid is now")
    await expectAccessible(anna, "outbid, with an error")

    for (const page of ["/me/bids", "/me/auctions", "/users/settings"]) {
      await open(anna, page)
      await expectAccessible(anna, page)
    }

    await open(anna, "/auctions/new")
    await anna.getByLabel("Title").fill("ab")
    await anna.getByLabel("Starting price").fill("x")
    await anna.getByLabel("Minimum raise").focus()
    await expect(anna.getByText("is invalid")).toBeVisible()
    await expectAccessible(anna, "form with errors")
  })
}
