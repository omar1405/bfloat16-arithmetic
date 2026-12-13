// Multiply two binary floats and round once to the requested destination format.
// The defaults implement BF16 x BF16 -> FP32, with the same exponent bias.
module fp_mul_widen #(
    parameter integer EXP_W = 8,
    parameter integer FRAC_W = 7,
    parameter integer OUT_FRAC_W = 23,
    parameter integer LATENCY = 4
) (
    input wire clk,
    input wire rst,
    input wire s_valid,
    input wire [EXP_W+FRAC_W:0] a,
    input wire [EXP_W+FRAC_W:0] b,
    output wire m_valid,
    output wire [EXP_W+OUT_FRAC_W:0] result,
    output wire [3:0] flags
);
    localparam integer OUT_W = EXP_W + OUT_FRAC_W + 1;
    localparam integer PROD_W = 2*(FRAC_W+1);
    localparam integer PRECISION_SCALE_W = $clog2(PROD_W+OUT_FRAC_W+1)+2;
    localparam integer SCALE_W = EXP_W+3 > PRECISION_SCALE_W
                               ? EXP_W+3 : PRECISION_SCALE_W;
    localparam signed [SCALE_W-1:0] BIAS = (1 << (EXP_W-1)) - 1;
    localparam signed [SCALE_W-1:0] ONE = 1;
    localparam integer INPUT_REG = LATENCY > 2 ? 1 : 0;
    localparam integer NORM_REG = LATENCY > 3 ? 1 : 0;
    // Further product registers let the tool pipeline a multiplier made of DSP blocks.
    localparam integer PRODUCT_REG = LATENCY > 5 ? 3 : LATENCY > 4 ? 2 : LATENCY > 1 ? 1 : 0;
    localparam integer OUTPUT_REG = LATENCY - INPUT_REG - PRODUCT_REG - NORM_REG;
    localparam [OUT_W-1:0] QNAN = {1'b0, {EXP_W{1'b1}}, 1'b1, {(OUT_FRAC_W-1){1'b0}}};

    wire [EXP_W+FRAC_W:0] in_a, in_b;
    wire input_valid, product_valid, pack_valid;
    wire sign_pack, nan_pack, invalid_pack, inf_pack;
    wire sign, sign_next, nan, nan_next, invalid, invalid_next, inf, inf_next;
    wire exp_zero_a, exp_zero_b, exp_ones_a, exp_ones_b;
    wire frac_zero_a, frac_zero_b, nan_a, nan_b, inf_a, inf_b;
    wire snan_a, snan_b, zero_a, zero_b;
    wire [EXP_W-1:0] exp_a, exp_b, eff_a, eff_b;
    wire [FRAC_W-1:0] frac_a, frac_b;
    wire [FRAC_W:0] sig_a, sig_b;
    wire signed [SCALE_W-1:0] unbiased_a, unbiased_b, exp_top, exp_next;
    wire [PROD_W-1:0] magnitude, mag_next;
    wire [OUT_W-1:0] finite_result, selected;
    wire [3:0] finite_flags, selected_flags;

    fp_delay #(.W(2*(EXP_W+FRAC_W+1)), .LATENCY(INPUT_REG)) input_stage (
        .clk(clk), .rst(rst), .s_valid(s_valid), .s_data({a,b}),
        .m_valid(input_valid), .m_data({in_a,in_b})
    );
    assign sign = in_a[EXP_W+FRAC_W] ^ in_b[EXP_W+FRAC_W];
    assign exp_a = in_a[FRAC_W +: EXP_W];
    assign exp_b = in_b[FRAC_W +: EXP_W];
    assign frac_a = in_a[FRAC_W-1:0];
    assign frac_b = in_b[FRAC_W-1:0];
    assign exp_zero_a = !(|exp_a);
    assign exp_zero_b = !(|exp_b);
    assign exp_ones_a = &exp_a;
    assign exp_ones_b = &exp_b;
    assign frac_zero_a = !(|frac_a);
    assign frac_zero_b = !(|frac_b);
    assign nan_a = exp_ones_a && !frac_zero_a;
    assign nan_b = exp_ones_b && !frac_zero_b;
    assign snan_a = nan_a && !frac_a[FRAC_W-1];
    assign snan_b = nan_b && !frac_b[FRAC_W-1];
    assign inf_a = exp_ones_a && frac_zero_a;
    assign inf_b = exp_ones_b && frac_zero_b;
    assign zero_a = exp_zero_a && frac_zero_a;
    assign zero_b = exp_zero_b && frac_zero_b;
    assign invalid = snan_a || snan_b || (inf_a && zero_b) || (inf_b && zero_a);
    assign nan = nan_a || nan_b || invalid;
    assign inf = inf_a || inf_b;

    assign eff_a = exp_zero_a ? {{(EXP_W-1){1'b0}}, 1'b1} : exp_a;
    assign eff_b = exp_zero_b ? {{(EXP_W-1){1'b0}}, 1'b1} : exp_b;
    assign unbiased_a = $signed({{(SCALE_W-EXP_W){1'b0}}, eff_a}) - BIAS;
    assign unbiased_b = $signed({{(SCALE_W-EXP_W){1'b0}}, eff_b}) - BIAS;
    assign exp_top = unbiased_a + unbiased_b + ONE;
    assign sig_a = {!exp_zero_a, frac_a};
    assign sig_b = {!exp_zero_b, frac_b};
    assign magnitude = sig_a * sig_b;

    fp_delay #(.W(PROD_W+SCALE_W+4), .LATENCY(PRODUCT_REG)) product_stage (
        .clk(clk), .rst(rst), .s_valid(input_valid),
        .s_data({magnitude,exp_top,sign,nan,invalid,inf}), .m_valid(product_valid),
        .m_data({mag_next,exp_next,sign_next,nan_next,invalid_next,inf_next})
    );
    fp_round #(
        .EXP_W(EXP_W), .FRAC_W(OUT_FRAC_W), .IN_W(PROD_W), .SCALE_W(SCALE_W),
        .TAG_W(4), .NORM_REG(NORM_REG)
    ) pack (
        .clk(clk), .rst(rst), .s_valid(product_valid),
        .s_tag({sign_next,nan_next,invalid_next,inf_next}), .m_valid(pack_valid),
        .m_tag({sign_pack,nan_pack,invalid_pack,inf_pack}),
        .sign(sign_next), .magnitude(mag_next), .exp_top(exp_next),
        .result(finite_result), .flags(finite_flags)
    );
    assign selected = nan_pack ? QNAN
                    : inf_pack ? {sign_pack, {EXP_W{1'b1}}, {OUT_FRAC_W{1'b0}}}
                    : finite_result;
    assign selected_flags = nan_pack ? {invalid_pack, 3'b000}
                          : inf_pack ? 4'b0000 : finite_flags;
    fp_delay #(.W(OUT_W+4), .LATENCY(OUTPUT_REG)) output_stage (
        .clk(clk), .rst(rst), .s_valid(pack_valid),
        .s_data({selected,selected_flags}), .m_valid(m_valid), .m_data({result,flags})
    );
endmodule
