package com.eksperimen.flashsale.controller;

import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

import com.eksperimen.flashsale.dto.BuyRequest;
import com.eksperimen.flashsale.dto.BuyResponse;
import com.eksperimen.flashsale.service.BuyResult;
import com.eksperimen.flashsale.service.FlashSaleService;

@RestController
@RequestMapping("/api/v1/buy")
public class FlashSaleController {

    private final FlashSaleService flashSaleService;

    public FlashSaleController(FlashSaleService flashSaleService) {
        this.flashSaleService = flashSaleService;
    }

    @PostMapping("/mysql-naive")
    public ResponseEntity<BuyResponse> buyMysqlNaive(@RequestBody BuyRequest req) {
        if (isInvalid(req)) {
            return badRequest("mysql-naive");
        }
        return toResponse(flashSaleService.buyMysqlNaive(req), "mysql-naive");
    }

    @PostMapping("/mysql-pessimistic")
    public ResponseEntity<BuyResponse> buyMysqlPessimistic(@RequestBody BuyRequest req) {
        if (isInvalid(req)) {
            return badRequest("mysql-pessimistic");
        }
        return toResponse(flashSaleService.buyMysqlPessimistic(req), "mysql-pessimistic");
    }

    @PostMapping("/redis-non-atomic")
    public ResponseEntity<BuyResponse> buyRedisNonAtomic(@RequestBody BuyRequest req) {
        if (isInvalid(req)) {
            return badRequest("redis-non-atomic");
        }
        return toResponse(flashSaleService.buyRedisNonAtomic(req), "redis-non-atomic");
    }

    // S4a: Redis + Lua Script (Sinkron ke MySQL)
    @PostMapping("/redis-lua")
    public ResponseEntity<BuyResponse> buyRedisLuaSync(@RequestBody BuyRequest req) {
        if (isInvalid(req)) {
            return badRequest("redis-lua");
        }
        return toResponse(flashSaleService.buyRedisLuaSync(req), "redis-lua");
    }

    // S4b: Redis + Lua Script (Asinkron ke MySQL - Performa In-Memory Optimal)
    @PostMapping("/redis-lua-async")
    public ResponseEntity<BuyResponse> buyRedisLuaAsync(@RequestBody BuyRequest req) {
        if (isInvalid(req)) {
            return badRequest("redis-lua-async");
        }
        return toResponse(flashSaleService.buyRedisLuaAsync(req), "redis-lua-async");
    }

    private boolean isInvalid(BuyRequest req) {
        return req == null
                || req.userId() == null || req.userId().isBlank()
                || req.productId() == null
                || req.qty() == null || req.qty() <= 0;
    }

    private ResponseEntity<BuyResponse> badRequest(String scenario) {
        return ResponseEntity.badRequest()
                .body(new BuyResponse("BAD_REQUEST", scenario, "Payload tidak valid"));
    }

    private ResponseEntity<BuyResponse> toResponse(BuyResult result, String scenario) {
        return switch (result) {
            case SUCCESS -> ResponseEntity.ok(
                    new BuyResponse("SUCCESS", scenario, "Pembelian berhasil")
            );
            case OUT_OF_STOCK -> ResponseEntity.status(HttpStatus.CONFLICT)
                    .body(new BuyResponse("OUT_OF_STOCK", scenario, "Stok habis atau tidak mencukupi"));
            case ALREADY_PURCHASED -> ResponseEntity.status(HttpStatus.CONFLICT)
                    .body(new BuyResponse("ALREADY_PURCHASED", scenario, "User sudah pernah membeli produk ini"));
            case PRODUCT_NOT_FOUND -> ResponseEntity.status(HttpStatus.NOT_FOUND)
                    .body(new BuyResponse("NOT_FOUND", scenario, "Produk tidak ditemukan"));
        };
    }
}
