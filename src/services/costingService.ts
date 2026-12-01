import type {
  CostFormulaConfig,
  ExciseConfig,
  ExciseCategoryConfig,
  Product,
  PurchaseInvoiceValues,
} from '../types/models'

export interface InvoiceCostDraft {
  numberOfCases: string
  bottlesPerCase: string
  looseBottles: string
  bottleSizeMl: string
  mrpPerBottle: string
  exciseCategory: string
  invoiceTotalMrp: string
  adValorem: string
  vatAmount: string
  tpfAmount: string
  otherCharges: string
  discount: string
  actualInvoicePayable: string
}

export interface CostCalculation {
  status: 'verified' | 'pending'
  source: 'actual-invoice-payable' | 'configured-formula' | 'permit-calculation' | 'pending'
  totalBottles: number
  calculatedTotalMrp: number
  acquisitionCost?: number
  costPerBottle?: number
  profitLossPerBottle?: number
  totalProfitLoss?: number
  profitPercentage?: number
  lossWarning: boolean
}

export const EMPTY_INVOICE_COST_DRAFT: InvoiceCostDraft = {
  numberOfCases: '',
  bottlesPerCase: '',
  looseBottles: '',
  bottleSizeMl: '',
  mrpPerBottle: '',
  exciseCategory: '',
  invoiceTotalMrp: '',
  adValorem: '',
  vatAmount: '',
  tpfAmount: '',
  otherCharges: '',
  discount: '',
  actualInvoicePayable: '',
}

export const EMPTY_COST_FORMULA: CostFormulaConfig = {
  enabled: false,
  verified: false,
  verifiedReference: '',
  components: {},
}

export const DEFAULT_EXCISE_CONFIG: ExciseConfig = {
  categories: [
    { name: 'Strong Beer', multiplier: 0.84, minFloor: 38, stdMl: 650, tpfBasis: 'CASE', tpfRate: 40 },
    { name: 'Cheap Brand', multiplier: 0.71, minFloor: 36, stdMl: 750, tpfBasis: 'BL', tpfRate: 20 },
    { name: 'General Brand', multiplier: 1.09, minFloor: 142, stdMl: 750, tpfBasis: 'BL', tpfRate: 20 },
    { name: 'Luxury Brand', multiplier: 1.10, minFloor: 185, stdMl: 750, tpfBasis: 'BL', tpfRate: 20 },
    { name: 'Elegant Brand', multiplier: 1.08, minFloor: 233, stdMl: 750, tpfBasis: 'BL', tpfRate: 20 },
    { name: 'Premium Brand', multiplier: 1.00, minFloor: 312, stdMl: 750, tpfBasis: 'BL', tpfRate: 20 },
    { name: 'Classic Premium Brand', multiplier: 0.66, minFloor: 530, stdMl: 750, tpfBasis: 'BL', tpfRate: 26.6667 },
    { name: 'Foreign Liquor (BIO)', multiplier: 0.24, minFloor: 0, stdMl: 750, tpfBasis: 'CASE', tpfRate: 400 },
  ],
  brandTpfOverrides: {
    'oaksmith gold': 26.6667,
  },
}

const roundMoney = (rupees: number) => Number(rupees.toFixed(2))

export function calculateExciseLine(
  cases: number,
  looseBottles: number,
  ml: number,
  mrpPaise: number,
  slab: ExciseCategoryConfig,
  brandTpfOverride?: number | null,
) {
  const bpcMap: Record<number, number> = { 750: 12, 650: 12, 375: 24, 180: 48 }
  const bpc = bpcMap[ml]
  if (!bpc) throw new Error(`Unsupported bottle size: ${ml} ml`)

  const mrp = mrpPaise / 100
  const totalBottles = cases * bpc + looseBottles
  const bl = Number((totalBottles * ml / 1000).toFixed(4))
  const totalMrp = Math.round(totalBottles * mrpPaise)
  const avlPerBottle = Math.max(mrp * 0.35 * slab.multiplier, slab.minFloor * ml / slab.stdMl)
  const totalAvl = roundMoney(avlPerBottle * totalBottles)
  const caseBottles = cases * bpc
  const caseVat = roundMoney(caseBottles * mrp * 0.1925)
  const looseVat = roundMoney(roundMoney(mrp * 0.1925) * looseBottles)
  const totalVat = roundMoney(caseVat + looseVat)
  const tpfRate = brandTpfOverride ?? slab.tpfRate
  const totalTpf = roundMoney(slab.tpfBasis === 'CASE'
    ? totalBottles / bpc * tpfRate
    : bl * tpfRate)
  const totalGovtDuty = roundMoney(totalAvl + totalVat + totalTpf)

  return {
    bpc,
    totalBottles,
    bl,
    totalMrp,
    avlPerBottle: roundMoney(avlPerBottle),
    totalAvl,
    totalVat,
    totalTpf,
    totalGovtDuty,
    dutyPerBottle: totalBottles > 0 ? roundMoney(totalGovtDuty / totalBottles) : 0,
  }
}

const numeric = (value: string) => {
  const parsed = Number(value)
  return Number.isFinite(parsed) && parsed >= 0 ? parsed : 0
}

const rupeesToPaise = (value: string) => Math.round(numeric(value) * 100)

export function bottlesPerCaseForMl(ml: number) {
  return ({ 750: 12, 650: 12, 375: 24, 180: 48 } as Record<number, number>)[ml] ?? 0
}

export function invoiceQuantity(draft: InvoiceCostDraft) {
  const ml = Math.floor(numeric(draft.bottleSizeMl))
  const configuredBpc = bottlesPerCaseForMl(ml)
  const bottlesPerCase = configuredBpc || Math.floor(numeric(draft.bottlesPerCase))
  return Math.floor(numeric(draft.numberOfCases)) * bottlesPerCase
    + Math.floor(numeric(draft.looseBottles))
}

export function hasInvoiceQuantity(draft: InvoiceCostDraft) {
  return [draft.numberOfCases, draft.bottlesPerCase, draft.looseBottles].some((value) => value !== '')
}

export function isValidInvoiceDraft(draft: InvoiceCostDraft) {
  const numericFields = [
    'numberOfCases', 'bottlesPerCase', 'looseBottles', 'bottleSizeMl',
    'mrpPerBottle', 'invoiceTotalMrp', 'adValorem', 'vatAmount',
    'tpfAmount', 'otherCharges', 'discount', 'actualInvoicePayable',
  ] as Array<keyof InvoiceCostDraft>
  const amounts = numericFields.map((key) => draft[key])
  if (amounts.some((value) => value !== '' && (!Number.isFinite(Number(value)) || Number(value) < 0))) return false
  const integerFields = [draft.numberOfCases, draft.bottlesPerCase, draft.looseBottles, draft.bottleSizeMl]
  if (integerFields.some((value) => value !== '' && !Number.isInteger(Number(value)))) return false
  const ml = Number(draft.bottleSizeMl || 0)
  return Number(draft.numberOfCases || 0) <= 0 || bottlesPerCaseForMl(ml) > 0 || Number(draft.bottlesPerCase || 0) > 0
}

export function buildInvoiceValues(
  draft: InvoiceCostDraft,
  brandName: string,
  bottleSize: string,
  fallbackMrp: number,
  totalBottles: number,
  exciseConfig?: ExciseConfig,
): PurchaseInvoiceValues {
  const mrpPerBottle = draft.mrpPerBottle === '' ? fallbackMrp : rupeesToPaise(draft.mrpPerBottle)
  const calculatedTotalMrp = Math.max(0, totalBottles) * mrpPerBottle
  const invoiceTotalMrp = draft.invoiceTotalMrp === '' ? undefined : rupeesToPaise(draft.invoiceTotalMrp)
  const bottleSizeMl = draft.bottleSizeMl === ''
    ? Number.parseInt(bottleSize, 10) || 0
    : Math.floor(numeric(draft.bottleSizeMl))
  const actualInvoicePayable = draft.actualInvoicePayable === ''
    ? undefined
    : rupeesToPaise(draft.actualInvoicePayable)

  let adValorem = rupeesToPaise(draft.adValorem)
  let vatAmount = rupeesToPaise(draft.vatAmount)
  let tpfAmount = rupeesToPaise(draft.tpfAmount)
  const categoryName = draft.exciseCategory
  const slab = exciseConfig?.categories.find((value) => value.name === categoryName)
  if (slab) {
    try {
      const override = exciseConfig?.brandTpfOverrides
        ? exciseConfig.brandTpfOverrides[brandName.trim().toLowerCase()]
        : undefined
      const calculated = calculateExciseLine(
        Math.floor(numeric(draft.numberOfCases)),
        Math.floor(numeric(draft.looseBottles)),
        bottleSizeMl,
        mrpPerBottle,
        slab,
        override,
      )
      adValorem = Math.round(calculated.totalAvl * 100)
      vatAmount = Math.round(calculated.totalVat * 100)
      tpfAmount = Math.round(calculated.totalTpf * 100)
    } catch {
      // Unsupported bottle size: retain manually entered permit values.
    }
  }

  return {
    originalInputs: { ...draft },
    brandName,
    bottleSizeMl,
    numberOfCases: Math.floor(numeric(draft.numberOfCases)),
    bottlesPerCase: Math.floor(numeric(draft.bottlesPerCase)),
    looseBottles: Math.floor(numeric(draft.looseBottles)),
    totalBottles,
    mrpPerBottle,
    invoiceTotalMrp,
    calculatedTotalMrp,
    adValorem,
    vatAmount,
    tpfAmount,
    otherCharges: rupeesToPaise(draft.otherCharges),
    discount: rupeesToPaise(draft.discount),
    actualInvoicePayable,
  }
}

export function calculatePurchaseCost(values: PurchaseInvoiceValues, _formula: CostFormulaConfig): CostCalculation {
  const totalBottles = values.totalBottles
  const calculatedTotalMrp = totalBottles * values.mrpPerBottle
  let acquisitionCost: number | undefined
  let source: CostCalculation['source'] = 'pending'

  if (values.actualInvoicePayable !== undefined) {
    acquisitionCost = values.actualInvoicePayable
    source = 'actual-invoice-payable'
  } else if (totalBottles > 0) {
    acquisitionCost = Math.max(0,
      values.calculatedTotalMrp
      - values.adValorem
      - values.vatAmount
      - values.tpfAmount
      + values.otherCharges
      - values.discount,
    )
    source = 'permit-calculation'
  }

  if (totalBottles <= 0 || acquisitionCost === undefined) {
    return { status: 'verified', source, totalBottles, calculatedTotalMrp, lossWarning: false }
  }

  const costPerBottle = Math.round(acquisitionCost / totalBottles)
  const profitLossPerBottle = values.mrpPerBottle - costPerBottle
  return {
    status: 'verified',
    source,
    totalBottles,
    calculatedTotalMrp,
    acquisitionCost,
    costPerBottle,
    profitLossPerBottle,
    totalProfitLoss: profitLossPerBottle * totalBottles,
    profitPercentage: costPerBottle > 0 ? profitLossPerBottle / costPerBottle * 100 : undefined,
    lossWarning: costPerBottle > values.mrpPerBottle,
  }
}

export function productCostMetrics(product: Product) {
  const profitLossPerBottle = product.mrp - product.purchasePrice
  return {
    verified: true as const,
    costPerBottle: product.purchasePrice,
    profitLossPerBottle,
    profitPercentage: product.purchasePrice > 0 ? profitLossPerBottle / product.purchasePrice * 100 : undefined,
    lossWarning: product.purchasePrice > product.mrp,
  }
}

export function formatRupees(paise?: number) {
  return paise === undefined ? '—' : `₹${(paise / 100).toFixed(2)}`
}
