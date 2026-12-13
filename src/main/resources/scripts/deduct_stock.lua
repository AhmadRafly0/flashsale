-- KEYS[1] = key stok produk (contoh: "flashsale:stock:1")
-- KEYS[2] = key set pembeli unik (opsional, contoh: "flashsale:buyers:1")
-- ARGV[1] = jumlah pembelian (qty)
-- ARGV[2] = user_id


local stock_key = KEYS[1]
local buyers_key = KEYS[2]
local qty = tonumber(ARGV[1])
local user_id = ARGV[2]


-- 1. (Opsional) Cek apakah user sudah pernah membeli (1 user maks 1 transaksi)
if buyers_key and buyers_key ~= "" then
    if redis.call("SISMEMBER", buyers_key, user_id) == 1 then
        return -2 -- Kode: User sudah pernah membeli
    end
end


-- 2. Ambil stok saat ini
local current_stock = tonumber(redis.call("GET", stock_key))
if not current_stock then
    return -1 -- Kode: Produk tidak ditemukan di Redis
end


-- 3. Validasi kecukupan stok
if current_stock < qty then
    return 0 -- Kode: Stok habis / tidak cukup
end


-- 4. Kurangi stok secara atomik
redis.call("DECRBY", stock_key, qty)


-- 5. (Opsional) Catat user ke set pembeli
if buyers_key and buyers_key ~= "" then
    redis.call("SADD", buyers_key, user_id)
end


return 1 -- Kode: Berhasil
