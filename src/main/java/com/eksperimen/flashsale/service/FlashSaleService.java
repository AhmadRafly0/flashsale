package com.eksperimen.flashsale.service;

import java.util.List;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Qualifier;
import org.springframework.dao.EmptyResultDataAccessException;
import org.springframework.data.redis.core.StringRedisTemplate;
import org.springframework.data.redis.core.script.DefaultRedisScript;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.scheduling.concurrent.ThreadPoolTaskExecutor;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import com.eksperimen.flashsale.dto.BuyRequest;

@Service
public class FlashSaleService {

    private static final Logger log = LoggerFactory.getLogger(FlashSaleService.class);

    private static final String STOCK_KEY_PREFIX = "flashsale:stock:";
    private static final String BUYERS_KEY_PREFIX = "flashsale:buyers:";

    private final JdbcTemplate jdbcTemplate;
    private final StringRedisTemplate stringRedisTemplate;
    private final DefaultRedisScript<Long> deductStockScript;
    private final ThreadPoolTaskExecutor orderWriterExecutor;

    public FlashSaleService(
            JdbcTemplate jdbcTemplate,
            StringRedisTemplate stringRedisTemplate,
            DefaultRedisScript<Long> deductStockScript,
            @Qualifier("orderWriterExecutor") ThreadPoolTaskExecutor orderWriterExecutor
    ) {
        this.jdbcTemplate = jdbcTemplate;
        this.stringRedisTemplate = stringRedisTemplate;
        this.deductStockScript = deductStockScript;
        this.orderWriterExecutor = orderWriterExecutor;
    }

    // =========================================================================
    // S1: MySQL Naive (Baseline 1 - Rentan Race Condition & Overselling)
    // =========================================================================
    public BuyResult buyMysqlNaive(BuyRequest req) {
        Integer stock;
        try {
            stock = jdbcTemplate.queryForObject(
                    "SELECT stock FROM products WHERE id = ?",
                    Integer.class,
                    req.productId()
            );
        } catch (EmptyResultDataAccessException e) {
            return BuyResult.PRODUCT_NOT_FOUND;
        }

        // Validasi di sisi aplikasi (celah TOCTOU terjadi di sini)
        if (stock == null || stock < req.qty()) {
            return BuyResult.OUT_OF_STOCK;
        }

        // Pengurangan stok tanpa penguncian baris
        jdbcTemplate.update(
                "UPDATE products SET stock = stock - ? WHERE id = ?",
                req.qty(),
                req.productId()
        );

        // Pencatatan pesanan
        insertOrder(req.userId(), req.productId(), req.qty(), "mysql-naive");
        return BuyResult.SUCCESS;
    }

    // =========================================================================
    // S2: MySQL Pessimistic Lock (Baseline 2 - Konsisten, tapi Row-Lock Contention)
    // =========================================================================
    @Transactional
    public BuyResult buyMysqlPessimistic(BuyRequest req) {
        Integer stock;
        try {
            // InnoDB menahan exclusive row lock hingga method ini selesai (COMMIT)
            stock = jdbcTemplate.queryForObject(
                    "SELECT stock FROM products WHERE id = ? FOR UPDATE",
                    Integer.class,
                    req.productId()
            );
        } catch (EmptyResultDataAccessException e) {
            return BuyResult.PRODUCT_NOT_FOUND;
        }

        if (stock == null || stock < req.qty()) {
            return BuyResult.OUT_OF_STOCK;
        }

        jdbcTemplate.update(
                "UPDATE products SET stock = stock - ? WHERE id = ?",
                req.qty(),
                req.productId()
        );

        insertOrder(req.userId(), req.productId(), req.qty(), "mysql-pessimistic");
        return BuyResult.SUCCESS;
    }

    // =========================================================================
    // S3: Redis Non-Atomik (Baseline 3 - In-Memory tapi tetap Overselling)
    // =========================================================================
    public BuyResult buyRedisNonAtomic(BuyRequest req) {
        String stockKey = STOCK_KEY_PREFIX + req.productId();

        // Operasi 1: Baca stok dari Redis
        String val = stringRedisTemplate.opsForValue().get(stockKey);
        if (val == null) {
            return BuyResult.PRODUCT_NOT_FOUND;
        }

        int stock = Integer.parseInt(val);
        // Validasi di aplikasi (celah TOCTOU terjadi antar perintah GET dan DECRBY)
        if (stock < req.qty()) {
            return BuyResult.OUT_OF_STOCK;
        }

        // Operasi 2: Kurangi stok secara terpisah
        stringRedisTemplate.opsForValue().decrement(stockKey, req.qty());

        // Pencatatan pesanan ke MySQL
        insertOrder(req.userId(), req.productId(), req.qty(), "redis-non-atomic");
        return BuyResult.SUCCESS;
    }

    // =========================================================================
    // S4a: Redis + Lua Script (Solusi Utama - Pencatatan Order Sinkron)
    // =========================================================================
    public BuyResult buyRedisLuaSync(BuyRequest req) {
        BuyResult luaResult = executeLuaDeduction(req);
        if (luaResult != BuyResult.SUCCESS) {
            return luaResult;
        }

        // Catat order ke MySQL secara langsung sebelum membalas 200 OK
        insertOrder(req.userId(), req.productId(), req.qty(), "redis-lua");
        return BuyResult.SUCCESS;
    }

    // =========================================================================
    // S4b: Redis + Lua Script (Solusi Utama - Pencatatan Order Asinkron)
    // =========================================================================
    public BuyResult buyRedisLuaAsync(BuyRequest req) {
        BuyResult luaResult = executeLuaDeduction(req);
        if (luaResult != BuyResult.SUCCESS) {
            return luaResult;
        }

        // Kirim tugas penulisan order ke antrean background agar 200 OK langsung kembali
        orderWriterExecutor.execute(() -> {
            try {
                insertOrder(req.userId(), req.productId(), req.qty(), "redis-lua-async");
            } catch (Exception ex) {
                log.error("Gagal menulis order asinkron untuk user={} product={}",
                        req.userId(), req.productId(), ex);
            }
        });

        return BuyResult.SUCCESS;
    }

    // Helper eksekusi skrip Lua atomik via EVALSHA
    private BuyResult executeLuaDeduction(BuyRequest req) {
        String stockKey = STOCK_KEY_PREFIX + req.productId();
        String buyersKey = BUYERS_KEY_PREFIX + req.productId();

        Long code = stringRedisTemplate.execute(
                deductStockScript,
                List.of(stockKey, buyersKey),
                String.valueOf(req.qty()),
                req.userId()
        );

        if (code == null || code == -1L) {
            return BuyResult.PRODUCT_NOT_FOUND;
        } else if (code == -2L) {
            return BuyResult.ALREADY_PURCHASED;
        } else if (code == 0L) {
            return BuyResult.OUT_OF_STOCK;
        } else if (code == 1L) {
            return BuyResult.SUCCESS;
        }

        throw new IllegalStateException("Kode kembalian Lua tidak dikenal: " + code);
    }

    // Helper INSERT order ke MySQL
    private void insertOrder(String userId, Long productId, Integer qty, String scenario) {
        jdbcTemplate.update(
                "INSERT INTO orders (user_id, product_id, qty, scenario) VALUES (?, ?, ?, ?)",
                userId,
                productId,
                qty,
                scenario
        );
    }
}
