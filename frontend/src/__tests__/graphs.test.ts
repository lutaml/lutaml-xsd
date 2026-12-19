import { describe, it, expect, afterAll, beforeAll } from 'vitest'
import puppeteer from 'puppeteer'
import { createServer } from 'http'
import { readFileSync } from 'fs'
import { resolve } from 'path'

const SPA_PATH = resolve(__dirname, '../../../tmp/metaschema_spa.html')

let server: ReturnType<typeof createServer>
let baseUrl: string

beforeAll(async () => {
  server = createServer((req, res) => {
    res.writeHead(200, { 'content-type': 'text/html' })
    res.end(readFileSync(SPA_PATH))
  })
  await new Promise<void>(done => server.listen(0, done))
  baseUrl = `http://127.0.0.1:${(server.address() as any).port}`
})

afterAll(async () => {
  server.close()
})

describe('graphs view over the generated metaschema SPA', () => {
  it('renders usage rows ranked by reference count and routes to type detail', async () => {
    const browser = await puppeteer.launch({ headless: true, args: ['--no-sandbox', '--disable-setuid-sandbox'] })
    try {
      const page = await browser.newPage()
      await page.goto(`${baseUrl}/#/graphs`, { waitUntil: 'domcontentloaded', timeout: 60000 })

      await page.waitForSelector('.usage-row', { timeout: 30000 })
      const rowCount = await page.$$eval('.usage-row', rows => rows.length)
      expect(rowCount).toBeGreaterThan(5)

      // ranked: first row count >= second row count
      const counts = await page.$$eval('.usage-count', els =>
        els.map(e => Number(e.textContent?.trim()))
      )
      expect(counts[0]).toBeGreaterThanOrEqual(counts[1])

      // expand the first row's used_by list
      await page.evaluate(() => {
        const el = document.querySelector('.usage-row .usage-toggle') as HTMLElement | null
        el?.click()
      })
      await page.waitForSelector('.usage-ref', { timeout: 15000 })
      const refCount = await page.$$eval('.usage-ref', els => els.length)
      expect(refCount).toBe(counts[0])

      // click-through routes to the type detail panel
      await page.evaluate(() => {
        const el = document.querySelector('.usage-ref') as HTMLElement | null
        el?.click()
      })
      await page.waitForFunction(
        () => !!document.querySelector('.detail-panel.open, .detail-panel:not([style*="none"])'),
        { timeout: 30000 }
      )
    } finally {
      await browser.close()
    }
  })

  it('renders derivation chains', async () => {
    const browser = await puppeteer.launch({ headless: true, args: ['--no-sandbox', '--disable-setuid-sandbox'] })
    try {
      const page = await browser.newPage()
      await page.goto(`${baseUrl}/#/graphs`, { waitUntil: 'domcontentloaded', timeout: 60000 })
      await page.waitForSelector('.usage-row', { timeout: 30000 })

      await page.evaluate(() => {
        const el = document.querySelector('.graphs-tabs .tab-btn:nth-child(2)') as HTMLElement | null
        el?.click()
      })
      await page.waitForSelector('.chain-row', { timeout: 15000 })
      const hopCount = await page.$$eval('.chain-hop', els => els.length)
      expect(hopCount).toBeGreaterThan(0)
      const multiHop = await page.$$eval('.chain-steps', els =>
        els.some(el => el.textContent?.includes('→'))
      )
      expect(multiHop).toBe(true)
    } finally {
      await browser.close()
    }
  })

  it('renders the schema dependency graph from build-time JSON', async () => {
    const browser = await puppeteer.launch({ headless: true, args: ['--no-sandbox', '--disable-setuid-sandbox'] })
    try {
      const page = await browser.newPage()
      await page.goto(`${baseUrl}/#/graphs`, { waitUntil: 'domcontentloaded', timeout: 60000 })
      await page.waitForSelector('.usage-row', { timeout: 30000 })

      await page.evaluate(() => {
        const el = document.querySelector('.graphs-tabs .tab-btn:nth-child(3)') as HTMLElement | null
        el?.click()
      })
      await page.waitForSelector('.dependency-group', { timeout: 15000 })
      const edges = await page.$$eval('.dependency-edge', els => els.length)
      expect(edges).toBeGreaterThan(0)
      const badges = await page.$$eval('.dependency-edge .badge', els =>
        els.map(e => e.textContent?.trim())
      )
      expect(badges).toContain('include')

      await page.evaluate(() => {
        const el = document.querySelector('.dependency-target') as HTMLElement | null
        el?.click()
      })
      await page.waitForFunction(
        () => !!document.querySelector('.detail-panel.open, .detail-panel:not([style*="none"])'),
        { timeout: 30000 }
      )
    } finally {
      await browser.close()
    }
  })

  it('renders the coverage summary wired to the coverage analyzer', async () => {
    const browser = await puppeteer.launch({ headless: true, args: ['--no-sandbox', '--disable-setuid-sandbox'] })
    try {
      const page = await browser.newPage()
      await page.goto(`${baseUrl}/#/graphs`, { waitUntil: 'domcontentloaded', timeout: 60000 })
      await page.waitForSelector('.usage-row', { timeout: 30000 })

      await page.evaluate(() => {
        const el = document.querySelector('.graphs-tabs .tab-btn:nth-child(4)') as HTMLElement | null
        el?.click()
      })
      await page.waitForSelector('.coverage-summary', { timeout: 15000 })
      const stats = await page.$$eval('.coverage-stat', els => els.length)
      expect(stats).toBe(4)
      const rows = await page.$$eval('.coverage-row', els => els.length)
      expect(rows).toBeGreaterThan(0)
    } finally {
      await browser.close()
    }
  })
})
