package com.eksperimen.flashsale.dto;

import com.fasterxml.jackson.annotation.JsonProperty;

public record BuyRequest(
        @JsonProperty("user_id") String userId,
        @JsonProperty("product_id") Long productId,
        @JsonProperty("qty") Integer qty
) {
}
