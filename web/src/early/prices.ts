export type Currency = "INR" | "USD";
/** The answers to "what would you pay a month". Ranges people can place themselves in, not prices on offer. */
export const PRICES: Record<Currency, [value: string, label: string][]> = {
  INR: [["free", "I'd stay on the free version"], ["low", "Up to ₹100"], ["mid", "₹100 to ₹250"], ["high", "More than ₹250"]],
  USD: [["free", "I'd stay on the free version"], ["low", "Up to $3"], ["mid", "$3 to $6"], ["high", "More than $6"]],
};
export function priceLabel(price: string | null, currency: string | null): string {
  if (!price) return "Didn't say";
  return (PRICES[currency === "USD" ? "USD" : "INR"].find(([v]) => v === price) ?? [])[1] ?? price;
}
