# WineBar POS

WineBar POS is an offline-first point-of-sale, inventory, purchase-cost, customer-credit, and reporting application for a wine and spirits retail shop in Assam.

The application runs on each browser/device using IndexedDB. When Supabase and Vercel synchronization are configured, it shares the product catalog, customers, purchases, sales, inventory movement, expenses, and settlements between connected devices.

## Features

- Offline-first POS with cash, UPI, card, and bill-to-credit payments
- Product, category, barcode, SKU, MRP, selling price, stock, and minimum-stock management
- Barcode scanning through the browser
- Case and loose-bottle stock receipts
- Assam excise category calculations for AVL, VAT, TPF, and bulk litres
- Final cost price and profit/loss calculation per bottle
- Optional other charges and discounts on purchase invoices
- Actual invoice payable override
- Opening stock, stock-in, stock-out, and physical stock adjustment ledgers
- Customer account balances and credit sales
- Daily settlements and operational reports
- CSV and Excel imports/exports
- 80 mm browser receipt printing
- Cloud, local, and offline account authentication
- Role-based access for Administrator, Manager, Cashier, and Inventory Staff
- Progressive Web App support for installation and offline use
- Secure Vercel-to-Supabase synchronization

## Stack

| Area | Technology |
|---|---|
| Frontend | React 19, TypeScript |
| Build tool | Vite 8 |
| Styling | CSS and Tailwind integration |
| Local database | Dexie / IndexedDB |
| Cloud database | Supabase Postgres |
| API | Vercel serverless functions |
| Authentication | Supabase-backed API with device offline login cache |
| Charts | Recharts |
| Barcode | ZXing |
| Exports | SheetJS, jsPDF |
| PWA | vite-plugin-pwa / Workbox |

## Project Structure

```text
api/
  auth.ts              Cloud authentication serverless endpoint
  [entity].ts          Catalog and operational synchronization endpoints
src/
  components/          POS, costing, layout, and shared UI components
  db/database.ts       Dexie IndexedDB schema
  pages/               Application screens
  services/            Auth, costing, sync, export, print, and seed logic
  stores/              Zustand authentication and cart state
  types/               Shared TypeScript models
supabase/
  schema.sql           Postgres tables, functions, triggers, and seed data
public/                Static icons and PWA assets
```

## Bottle and Excise Calculation Rules

The standard bottle count is derived by bottle size:

| Bottle size | Bottles per case |
|---:|---:|
| 750 ml | 12 |
| 650 ml | 12 |
| 375 ml | 24 |
| 180 ml | 48 |

```text
Total Bottles = (Cases × Bottles per Case) + Loose Bottles
Bulk Litres  = (Total Bottles × Bottle Size in ml) / 1000
Total MRP    = Total Bottles × MRP per Bottle
```

### Ad Valorem Levy

Assam Excise uses a 65% abatement. The assessment is therefore 35% of MRP:

```text
AVL per Bottle =
  max(
    MRP × 0.35 × Category Multiplier,
    Volume-Scaled Minimum Floor
  )

Volume-Scaled Minimum Floor =
  Category Min Floor × (Bottle Size / Category Standard Size)

Total AVL = Round(AVL per Bottle × Total Bottles, 2 decimals)
```

### VAT

VAT is calculated at 19.25% of printed MRP.

```text
Case VAT  = Round(Case Bottles × MRP × 0.1925, 2 decimals)
Loose VAT = Round(Round(MRP × 0.1925, 2 decimals) × Loose Bottles, 2 decimals)
Total VAT = Case VAT + Loose VAT
```

Loose-bottle VAT is rounded per bottle before multiplying.

### Transport Pass Fee

TPF is calculated by bulk litres for volume-based categories and by full/partial cases for case-based categories:

```text
Volume TPF = Round(Bulk Litres × TPF per BL, 2 decimals)
Case TPF   = Round((Total Bottles / Bottles per Case) × TPF per Case, 2 decimals)
```

Brand-specific TPF overrides take precedence over the category TPF rate.

### Final Cost Price

The actual invoice payable, when entered, is the final acquisition cost.

Otherwise, the calculated permit acquisition cost is:

```text
Acquisition Cost =
  Total MRP
  - Total AVL
  - Total VAT
  - Total TPF
  + Other Charges
  - Discount

Cost Price per Bottle =
  Round(Acquisition Cost / Total Bottles, nearest paise)

Profit/Loss per Bottle =
  MRP per Bottle - Cost Price per Bottle
```

There is no pending-verification stage for the permit calculation. A line is calculated directly when valid bottle quantity and excise inputs are available.

The default Assam excise category configuration is:

| Category | AVL multiplier | Min floor / standard bottle | TPF |
|---|---:|---:|---|
| Strong Beer | 0.84 | ₹38 / 650 ml | ₹40 / case |
| Cheap Brand | 0.71 | ₹36 / 750 ml | ₹20 / BL |
| General Brand | 1.09 | ₹142 / 750 ml | ₹20 / BL |
| Luxury Brand | 1.10 | ₹185 / 750 ml | ₹20 / BL |
| Elegant Brand | 1.08 | ₹233 / 750 ml | ₹20 / BL |
| Premium Brand | 1.00 | ₹312 / 750 ml | ₹20 / BL |
| Classic Premium Brand | 0.66 | ₹530 / 750 ml | ₹26.6667 / BL |
| Foreign Liquor (BIO) | 0.24 | ₹0 / 750 ml | ₹400 / case |

The category rates can be edited in **Settings** and must be updated from the applicable official Excise notification. The Oaksmith Gold brand example can use a ₹26.6667/BL TPF override.

## Local Development

### Requirements

- Node.js 20 or newer
- npm
- A modern browser with IndexedDB and PWA support
- Optional: a Supabase project and Vercel account for cloud features

### Install and run

```bash
npm install
npm run dev
```

Open the URL printed by Vite, normally `http://localhost:5173`.

Available commands:

```bash
npm run dev      # Start the Vite development server
npm run build    # Run TypeScript compilation and create dist/
npm run lint     # Run Oxlint
npm run preview  # Preview the production build locally
```

The browser database is local to the current browser and origin. Clearing site data removes local IndexedDB records, users, settings, and offline data that have not been preserved in Supabase.

## Initial Setup

1. Run `supabase/schema.sql` in the Supabase SQL editor.
2. Deploy the Vercel serverless API.
3. Configure the Vercel environment variables described below.
4. Open the application.
5. If no cloud administrator exists, create the first administrator through the login setup screen.
6. Configure shop settings and excise categories.
7. Open **Device Sync** on every browser/device and enter the shared API key.

Do not insert passwords or seed users manually.

## Supabase Setup

1. Create a Supabase project.
2. Open **Supabase Dashboard → SQL Editor**.
3. Run [`supabase/schema.sql`](./supabase/schema.sql).
4. Copy the project URL and service-role key for Vercel.

Keep the service-role key on the server only. Never prefix it with `VITE_` or place it in browser code.

The schema creates the users, authentication login-attempt, categories, products, customers, sales, purchase, inventory, expense, settlement, excise category, brand, audit, and settings structures used by the application.

The SQL file is designed for repeat execution. It contains `if not exists`, `alter table ... add column if not exists`, and conflict-safe seed statements where applicable.

## Vercel Environment Variables

Configure these variables in **Vercel Project → Settings → Environment Variables**:

| Variable | Required | Purpose |
|---|---:|---|
| `SUPABASE_URL` | Yes | Supabase project URL |
| `SUPABASE_SERVICE_ROLE_KEY` | Yes | Server-only Supabase service-role key |
| `SYNC_API_KEY` | Yes | Shared API key used by devices for catalog and data synchronization |
| `SUPABASE_AUTH_TOKEN_SECRET` | Recommended | Secret used to sign short-lived administrator API session tokens |

If `SUPABASE_AUTH_TOKEN_SECRET` is not set, the authentication endpoint uses `SUPABASE_SERVICE_ROLE_KEY` to sign session tokens.

Redeploy after changing server environment variables.

## Deployment

The project includes a [`vercel.json`](./vercel.json) rewrite that sends non-API routes to `index.html`, allowing React Router routes to work on direct navigation.

```bash
npm install
npm run build
```

Deploy the repository to Vercel or preview the generated `dist/` directory on a static host that supports SPA fallback routing.

Both Vercel serverless directories and React routes are required for full functionality:

- `/api/auth` — authentication and user management
- `/api/catalog` — shared product and category synchronization
- `/api/customers` — customer synchronization
- `/api/sales` — sales and payment synchronization
- `/api/purchases` — purchase invoice and batch synchronization
- `/api/inventory` — inventory ledger synchronization
- `/api/expenses` — expense synchronization
- `/api/settlements` — daily settlement synchronization
- `/api/health` — database/API health check

## Authentication and Roles

Supported roles:

- `ADMIN`
- `MANAGER`
- `CASHIER`
- `INVENTORY_STAFF`

The first cloud administrator is created through the initial setup screen.

Passwords are not stored in plain text:

- Supabase receives salted scrypt password hashes.
- Legacy SHA-256 device hashes are upgraded after the next successful login.
- A compatible offline login hash is cached only on devices where that account has signed in.
- Login attempts are temporarily locked after five failed attempts for 15 minutes.

User management for cloud accounts requires an active administrator session.

Offline login is a device convenience. It does not bypass server-side administrator operations or replace Supabase authentication when the cloud API is available.

## Data Synchronization

Device synchronization is separate from browser-local authentication and shop settings.

1. Configure the same `SYNC_API_KEY` in Vercel.
2. Open **Device Sync** on each device.
3. Enter that key and save it locally.
4. Use the synchronization button or synchronize when prompted.

Each browser keeps its own copy of the sync key. It is not shared by setting the key on another device.

Changes remain usable offline and are added to a local sync queue. When connectivity returns, the queue sends them to Supabase.

## Operational Workflow

1. Add categories and products.
2. Enter MRP, size, selling price, barcode, and opening stock.
3. Receive inventory through **Stock In**.
4. Enter cases, loose bottles, ML, MRP, excise category, levies, charges, and discount.
5. Enter the actual invoice payable if available.
6. Confirm stock in.
7. Make sales through the POS.
8. Close the day through settlement.
9. Review purchases, inventory valuation, reports, and profits.

## Resetting the Shared Product Catalog

Use this only to intentionally remove all shared products. It does not need to run during normal setup.

```sql
begin;

delete from public.products;

insert into public.settings (key, value)
values (
  'product_catalog_reset',
  jsonb_build_object('resetAt', now())
)
on conflict (key) do update set
  value = excluded.value,
  updated_at = now();

commit;
```

Close or refresh all connected devices after the reset, then synchronize. The catalog reset marker removes older cached products while preserving products created after the reset.

## Browser Printing

The app prints 80 mm receipts through the browser print dialog.

For a thermal printer:

1. Connect the printer through USB or the operating system.
2. Open the print dialog.
3. Select the 80 mm thermal-printer paper profile.
4. Disable browser headers and footers.
5. Test a short receipt before printing live transactions.

## Security

- Never commit Supabase service-role keys or sync API keys.
- Use strong, unique production passwords and API keys.
- Restrict Vercel environment variables to server-side use.
- Configure Supabase network and API controls for the deployment.
- Use HTTPS for every deployed device.
- Restrict administrator access to trusted users.
- Treat CSV imports, barcode values, and displayed prices as untrusted input.
- Back up Supabase regularly.
- The sync API key authorizes device synchronization, not individual POS login roles.

## Troubleshooting

### Cloud setup status is unavailable

- Confirm `/api/auth` is deployed.
- Check `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY`.
- Run the latest `supabase/schema.sql`.
- Redeploy Vercel after changing environment variables.

### Device synchronization fails

- Check `SYNC_API_KEY` on Vercel.
- Enter exactly the same key in **Device Sync** on the browser.
- Open `/api/health` through the app's health/sync check.
- Confirm Supabase tables and permissions are present.

### The application does not navigate correctly

- Confirm the Vercel SPA rewrite is deployed.
- If hosting outside Vercel, configure an SPA fallback to `index.html`.

### Existing users cannot log in offline

- Sign in once while the cloud API is available.
- Confirm the account is active.
- Legacy device accounts must be recreated through the cloud user-management workflow.

### Inventory or purchase values appear incorrect

- Confirm bottle size is one of 750, 650, 375, or 180 ml.
- Confirm the correct excise category is selected.
- Verify MRP is in rupees.
- Verify cases, loose bottles, category rates, TPF basis, and brand TPF overrides.
- Enter actual invoice payable to bypass permit-duty acquisition calculation.

## Production Checklist

- [ ] Latest schema run in Supabase
- [ ] Supabase URL and service-role key configured in Vercel
- [ ] Strong sync API key configured
- [ ] Authentication token secret configured
- [ ] Initial cloud administrator created
- [ ] Shop details configured
- [ ] Excise categories verified against the current notification
- [ ] Brand TPF overrides verified
- [ ] Sync tested on every POS device
- [ ] Thermal printer test completed
- [ ] Supabase backups enabled
- [ ] HTTPS-only production domain configured
