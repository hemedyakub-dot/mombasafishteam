// Fish offers: a price cut the counter takes off by itself (table mfm_shop_offers, set in Shop Admin by the owner).
const today = () => new Date(Date.now() + 3 * 36e5).toISOString().slice(0, 10);   // Kenya date
export const isLive = (o, d = today()) => !o.ended && o.from <= d && (!o.to || o.to >= d);
export const cutPrice = (price, kind, value) => kind === 'pct' ? Math.round(price * (1 - value / 100)) : price - value;
export const offerText = o => o.kind === 'pct' ? `${Number(o.value)}% off` : `KES ${Number(o.value).toLocaleString('en-KE')} off each kilo`;
// the best running offer for a product, or null: { id, name, price }
export function offerFor(p, data) {
  if (!data || !p || !(data.fish || []).includes(p.id)) return null;
  return (data.offers || []).filter(o => isLive(o) && (!o.products || o.products.includes(p.id)))
    .map(o => ({ id: o.id, name: o.name, price: cutPrice(Number(p.price), o.kind, Number(o.value)) }))
    .filter(o => o.price > 0 && o.price < Number(p.price)).sort((a, b) => a.price - b.price)[0] || null;
}
