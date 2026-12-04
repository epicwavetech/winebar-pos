// Vercel serverless function: handles /api/health, /api/catalog, /api/customers, /api/sales,
// /api/purchases, /api/expenses, /api/settlements and /api/inventory.
// Uses the Supabase SERVICE ROLE key (server-side only — never put it in a VITE_ variable).
import { createClient } from '@supabase/supabase-js'
import { createHmac, timingSafeEqual } from 'node:crypto'

type Row = Record<string, any>

const reply = (body: unknown, status = 200) => Response.json(body, { status })

function authorized(request: Request) {
  void request
  return true
}

type UserRole = 'ADMIN' | 'MANAGER' | 'CASHIER' | 'INVENTORY_STAFF'

type Claims = { sub: string; exp: number }

function tokenSecret() {
  return process.env.SUPABASE_AUTH_TOKEN_SECRET || process.env.SUPABASE_SERVICE_ROLE_KEY
}

function readToken(request: Request): Claims | null {
  const secret = tokenSecret()
  const value = request.headers.get('authorization')
  if (!secret || !value?.startsWith('Bearer ')) return null
  const [payload, signature] = value.slice(7).split('.')
  if (!payload || !signature) return null
  const expected = createHmac('sha256', secret).update(payload).digest()
  const actual = Buffer.from(signature, 'base64url')
  if (actual.length !== expected.length || !timingSafeEqual(actual, expected)) return null
  try {
    const claims = JSON.parse(Buffer.from(payload, 'base64url').toString()) as Claims
    return claims.sub && claims.exp > Math.floor(Date.now() / 1000) ? claims : null
  } catch {
    return null
  }
}

async function requireUser(request: Request, allowedRoles: UserRole[]) {
  const claims = readToken(request)
  if (!claims) return null
  const { data, error } = await supabase().from('users')
    .select('id, role, active')
    .eq('id', claims.sub)
    .maybeSingle()
  if (error || !data?.active) return null
  return allowedRoles.includes(data.role as UserRole) ? data as { id: string; role: UserRole; active: boolean } : null
}

function supabase() {
  const url = process.env.SUPABASE_URL
  const key = process.env.SUPABASE_SERVICE_ROLE_KEY
  if (!url || !key) throw new Error('SUPABASE_URL / SUPABASE_SERVICE_ROLE_KEY are not set on the server')
  return createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } })
}

function validText(value: unknown, maxLength = 500) {
  return typeof value === 'string' && value.length <= maxLength
}

function validInteger(value: unknown, minimum = 0, maximum = 1_000_000_000) {
  return Number.isInteger(value) && Number(value) >= minimum && Number(value) <= maximum
}

function validDecimal(value: unknown, minimum = 0, maximum = 1_000_000) {
  return typeof value === 'number' && Number.isFinite(value) && value >= minimum && value <= maximum
}

function validId(value: unknown) {
  return typeof value === 'string' && /^[A-Za-z0-9._:-]{1,128}$/.test(value)
}

async function upsertChunks(table: string, rows: Row[], onConflict = 'id') {
  const client = supabase()
  for (let i = 0; i < rows.length; i += 500) {
    const { error } = await client.from(table).upsert(rows.slice(i, i + 500), { onConflict })
    if (error) throw new Error(`${table}: ${error.message}`)
  }
}

async function readAll(client: ReturnType<typeof supabase>, table: string) {
  const rows: Row[] = []
  for (let offset = 0; ; offset += 1000) {
    const { data, error } = await client.from(table).select('*').range(offset, offset + 999)
    if (error) throw new Error(`${table}: ${error.message}`)
    rows.push(...(data ?? []))
    if (!data || data.length < 1000) return rows
  }
}

const toCategory = (c: Row) => {
  if (!validId(c.id) || !validText(c.name, 100)) throw new Error('Invalid category data')
  return { id: c.id, name: c.name, icon: validText(c.icon, 20) ? c.icon : '', color: /^#[0-9a-f]{6}$/i.test(c.color || '') ? c.color : '#64748b', sort_order: validInteger(c.sortOrder, 0, 10000) ? c.sortOrder : 0, active: c.active !== false }
}
const toCustomer = (c: Row) => ({
  id: c.id, name: c.name, phone: c.phone ?? '', created_at: c.createdAt,
})

const toProduct = (p: Row) => {
  if (!validId(p.id) || !validText(p.name, 200) || !validText(p.brand, 200)
    || !validText(p.bottleSize, 30) || !validText(p.barcode, 100) || !validText(p.sku, 100)
  ) throw new Error('Invalid product data')
  for (const field of [p.purchasePrice, p.sellingPrice, p.mrp, p.openingStock, p.currentStock, p.minimumStock]) {
    if (!validInteger(field, 0)) throw new Error('Invalid product numeric data')
  }
  if (!validDecimal(p.taxRate, 0, 100)) throw new Error('Invalid product tax rate')
  return {
    id: p.id, name: p.name, brand: p.brand ?? '', category_id: validId(p.categoryId) ? p.categoryId : null,
    bottle_size: p.bottleSize ?? '', barcode: p.barcode ?? '', sku: p.sku ?? '',
    purchase_price: p.purchasePrice, selling_price: p.sellingPrice, mrp: p.mrp,
    purchase_price_status: p.purchasePriceStatus === 'verified' ? 'verified' : 'pending',
    purchase_price_source: p.purchasePriceSource === 'permit-calculation' ? 'permit-calculation'
      : p.purchasePriceSource === 'actual-invoice-payable' ? 'actual-invoice-payable'
      : p.purchasePriceSource === 'configured-formula' ? 'configured-formula' : 'pending',
    tax_rate: p.taxRate, opening_stock: p.openingStock, current_stock: p.currentStock,
    minimum_stock: p.minimumStock, image: validText(p.image, 500) ? p.image : null, active: p.active !== false,
    created_at: validText(p.createdAt, 100) ? p.createdAt : new Date().toISOString(),
    updated_at: validText(p.updatedAt, 100) ? p.updatedAt : p.createdAt,
  }
}

const toLedger = (t: Row) => {
  if (!validId(t.id) || !validText(t.reference, 100) || !validText(t.productName, 200)
    || !validInteger(t.stockIn, 0) || !validInteger(t.stockOut, 0) || !validInteger(t.balance, 0)
  ) throw new Error('Invalid inventory ledger data')
  if (!['OPENING_STOCK','PURCHASE_IN','SALE_OUT','ADJUSTMENT_IN','ADJUSTMENT_OUT','DAMAGE','EXPIRED'].includes(t.type)) {
    throw new Error('Invalid inventory transaction type')
  }
  return {
    id: t.id, reference: t.reference, product_id: validId(t.productId) ? t.productId : null, product_name: t.productName,
    type: t.type, stock_in: t.stockIn, stock_out: t.stockOut, balance: t.balance,
    reason: validText(t.reason, 500) ? t.reason : null, user_id: validId(t.userId) ? t.userId : null,
    created_at: validText(t.createdAt, 100) ? t.createdAt : new Date().toISOString(),
  }
}

async function handle(request: Request): Promise<Response> {
  const entity = new URL(request.url).pathname.replace(/\/+$/, '').split('/').pop()
  if (!authorized(request)) return reply({ error: 'Unauthorized synchronization API key' }, 401)
  try {
    const client = supabase()

    if (entity === 'health') {
      if (!await requireUser(request, ['ADMIN', 'MANAGER', 'CASHIER', 'INVENTORY_STAFF'])) {
        return reply({ error: 'Authenticated user session required' }, 401)
      }
      const { error } = await client.from('settings').select('key').limit(1)
      if (error) throw new Error(`Database check failed: ${error.message}`)
      return reply({ ok: true })
    }
    if (request.method === 'GET' && entity === 'customers') {
      if (!await requireUser(request, ['ADMIN', 'MANAGER', 'CASHIER', 'INVENTORY_STAFF'])) {
        return reply({ error: 'Authenticated user session required' }, 401)
      }
      return reply(await readAll(client, 'customers'))
    }
    if (request.method === 'GET' && entity === 'catalog') {
      if (!await requireUser(request, ['ADMIN', 'MANAGER', 'CASHIER', 'INVENTORY_STAFF'])) {
        return reply({ error: 'Authenticated user session required' }, 401)
      }
      const [categories, products, reset] = await Promise.all([
        readAll(client, 'categories'),
        readAll(client, 'products'),
        client.from('settings').select('value').eq('key', 'product_catalog_reset').maybeSingle(),
      ])
      if (reset.error) throw new Error(`Catalog reset marker: ${reset.error.message}`)
      return reply({ categories, products, productResetAt: reset.data?.value?.resetAt })
    }
    if (request.method !== 'POST') return reply({ error: 'Method not allowed' }, 405)
    const body = (await request.json()) as Row

    switch (entity) {
      case 'customers': {
        if (!await requireUser(request, ['ADMIN', 'MANAGER', 'CASHIER', 'INVENTORY_STAFF'])) {
          return reply({ error: 'Authenticated user session required' }, 401)
        }
        const { error } = await client.from('customers').upsert([toCustomer(body)], {
          onConflict: 'id',
          ignoreDuplicates: true,
        })
        if (error) throw new Error(`customers: ${error.message}`)
        return reply({ ok: true })
      }

      case 'catalog':
        if (!await requireUser(request, ['ADMIN', 'MANAGER', 'CASHIER', 'INVENTORY_STAFF'])) {
          return reply({ error: 'Catalog access requires an authorized role' }, 403)
        }
        await upsertChunks('categories', (body.categories ?? []).map(toCategory))
        await upsertChunks('products', (body.products ?? []).map(toProduct))
        return reply({ ok: true })

      case 'inventory':
        if (!await requireUser(request, ['ADMIN', 'MANAGER', 'CASHIER', 'INVENTORY_STAFF'])) {
          return reply({ error: 'Inventory access requires an authorized role' }, 403)
        }
        const transactions = (body.transactions ?? []).map(toLedger)
        for (let i = 0; i < transactions.length; i += 500) {
          const chunk = transactions.slice(i, i + 500)
          const productIds = [...new Set(chunk.flatMap((transaction) => transaction.product_id ? [transaction.product_id] : []))]
          if (productIds.length) {
            const { data, error } = await client.from('products').select('id').in('id', productIds)
            if (error) throw new Error(`products: ${error.message}`)
            const existingProductIds = new Set((data ?? []).map((product) => product.id))
            for (const transaction of chunk) {
              if (transaction.product_id && !existingProductIds.has(transaction.product_id)) {
                transaction.product_id = null
              }
            }
          }
          await upsertChunks('inventory_transactions', chunk)
        }
        return reply({ ok: true })

      case 'sales': {
        if (!await requireUser(request, ['ADMIN', 'MANAGER', 'CASHIER'])) {
          return reply({ error: 'Sale access requires an authorized role' }, 403)
        }
        const { data, error } = await client.rpc('sync_sale', { payload: body })
        if (error) throw new Error(`sales: ${error.message}`)
        return reply({ ok: true, result: data })
      }

      case 'purchases': {
        if (!await requireUser(request, ['ADMIN', 'MANAGER', 'CASHIER', 'INVENTORY_STAFF'])) {
          return reply({ error: 'Purchase access requires an authorized role' }, 403)
        }
        await upsertChunks('purchases', [{
          id: body.id, reference: body.reference, created_at: body.createdAt,
          supplier_note: body.supplierNote ?? null, total: body.total ?? 0, cost_status: body.costStatus ?? 'pending', user_id: body.userId ?? null,
        }])
        await upsertChunks('purchase_items', (body.items ?? []).map((i: Row) => ({
          id: i.id, purchase_id: body.id, product_id: i.productId || null, product_name: i.productName,
          bottle_size: i.bottleSize ?? '', quantity: i.quantity, purchase_rate: i.purchaseRate ?? 0,
          acquisition_cost: i.acquisitionCost ?? 0,
          cost_status: i.costStatus ?? 'pending', cost_source: i.costSource ?? 'pending',
          invoice_values: i.invoiceValues ?? {}, formula_snapshot: i.formulaSnapshot ?? null,
          batch_number: i.batchNumber ?? null,
        })))
        return reply({ ok: true })
      }

      case 'expenses':
        if (!await requireUser(request, ['ADMIN', 'MANAGER', 'CASHIER', 'INVENTORY_STAFF'])) {
          return reply({ error: 'Expense access requires an authorized role' }, 403)
        }
        await upsertChunks('expenses', [{
          id: body.id, title: body.title, category: body.category ?? 'Other operating expenses',
          amount: body.amount ?? 0, date: body.date, payment_method: body.paymentMethod ?? 'CASH',
          description: body.description ?? '', user_id: body.userId ?? null, created_at: body.createdAt,
        }])
        return reply({ ok: true })

      case 'settlements':
        if (!await requireUser(request, ['ADMIN', 'MANAGER'])) {
          return reply({ error: 'Settlement access requires an authorized role' }, 403)
        }
        await upsertChunks('settlements', [{
          id: body.id, business_date: body.businessDate, opening_cash: body.openingCash ?? 0,
          cash_sales: body.cashSales ?? 0, upi_sales: body.upiSales ?? 0, card_sales: body.cardSales ?? 0,
          other_sales: body.otherSales ?? 0, credit_sales: body.creditSales ?? 0, cash_expenses: body.cashExpenses ?? 0,
          expected_cash: body.expectedCash ?? 0, actual_cash: body.actualCash ?? 0,
          shortage: body.shortage ?? 0, excess: body.excess ?? 0, total_bills: body.totalBills ?? 0,
          bottles_sold: body.bottlesSold ?? 0, status: body.status ?? 'open',
          closed_by: body.closedBy ?? null, closed_at: body.closedAt ?? null,
        }])
        return reply({ ok: true })

      default:
        return reply({ error: `Unknown endpoint: ${entity}` }, 404)
    }
  } catch (error) {
    return reply({ error: error instanceof Error ? error.message : 'Server error' }, 500)
  }
}

export function GET(request: Request) { return handle(request) }
export function POST(request: Request) { return handle(request) }
