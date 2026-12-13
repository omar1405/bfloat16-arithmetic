// Pack a finite magnitude using round to nearest, ties to even.
// exp_top is the unbiased exponent associated with bit IN_W-1 of magnitude.
// NORM_REG and SHIFT_REG place a register after the normalizing shift and after
// the subnormal shift. tag travels with the value. With both at 0 the module is
// combinational and clk is unused.
module fp_round #(
    parameter integer EXP_W = 8,
    parameter integer FRAC_W = 23,
    parameter integer IN_W = 16,
    parameter integer SCALE_W = EXP_W + 3,
    parameter integer TAG_W = 1,
    parameter integer NORM_REG = 0,
    parameter integer SHIFT_REG = 0
) (
    input wire clk,
    input wire rst,
    input wire s_valid,
    input wire [TAG_W-1:0] s_tag,
    input wire sign,
    input wire [IN_W-1:0] magnitude,
    input wire signed [SCALE_W-1:0] exp_top,
    output wire m_valid,
    output wire [TAG_W-1:0] m_tag,
    output wire [EXP_W+FRAC_W:0] result,
    output wire [3:0] flags
);
    localparam integer ROUND_W = FRAC_W + 4;
    localparam integer NORM_W = IN_W < ROUND_W ? ROUND_W : IN_W;
    localparam integer COUNT_W = $clog2(NORM_W);
    localparam signed [SCALE_W-1:0] BIAS = (1 << (EXP_W-1)) - 1;
    localparam signed [SCALE_W-1:0] EMIN = 1 - BIAS;
    localparam signed [SCALE_W-1:0] EMAX = BIAS;
    wire [NORM_W-1:0] padded, normalized, norm_value, gradual;
    wire norm_valid, norm_sign, norm_zero, pack_sign;
    wire [TAG_W-1:0] norm_tag;
    wire [COUNT_W-1:0] leading_zeros;
    wire signed [SCALE_W-1:0] norm_exponent, exponent, sub_shift, packed_exponent;
    wire signed [SCALE_W-1:0] floor_exponent, pack_exponent;
    wire [ROUND_W-1:0] short_value, window;
    wire [FRAC_W+1:0] rounded;
    wire increment, discarded, normal_result, overflow, is_zero;
    wire [EXP_W-1:0] exp_bits;

    assign padded = {magnitude, {(NORM_W-IN_W){1'b0}}};
    fp_normalize #(.W(NORM_W)) normalize (
        .value(padded), .normalized(normalized), .distance(leading_zeros)
    );
    assign norm_exponent = exp_top - $signed({{(SCALE_W-COUNT_W){1'b0}}, leading_zeros});
    fp_delay #(.W(NORM_W+SCALE_W+TAG_W+2), .LATENCY(NORM_REG)) norm_stage (
        .clk(clk), .rst(rst), .s_valid(s_valid),
        .s_data({normalized,norm_exponent,s_tag,sign,!(|magnitude)}), .m_valid(norm_valid),
        .m_data({norm_value,exponent,norm_tag,norm_sign,norm_zero})
    );
    assign sub_shift = exponent < EMIN ? EMIN - exponent : {SCALE_W{1'b0}};
    fp_shift_right_jam #(.W(NORM_W), .SHIFT_W(SCALE_W)) denormalize (
        .value(norm_value), .distance(sub_shift), .shifted(gradual)
    );

    generate
        if (NORM_W == ROUND_W) begin : full_window
            assign short_value = gradual;
        end else begin : short_window
            assign short_value = {gradual[NORM_W-1:NORM_W-ROUND_W+1],
                             |gradual[NORM_W-ROUND_W:0]};
        end
    endgenerate
    assign floor_exponent = exponent < EMIN ? EMIN : exponent;
    fp_delay #(.W(ROUND_W+SCALE_W+TAG_W+2), .LATENCY(SHIFT_REG)) shift_stage (
        .clk(clk), .rst(rst), .s_valid(norm_valid),
        .s_data({short_value,floor_exponent,norm_tag,norm_sign,norm_zero}), .m_valid(m_valid),
        .m_data({window,pack_exponent,m_tag,pack_sign,is_zero})
    );

    assign discarded = |window[2:0];
    assign increment = window[2] && (window[1] || window[0] || window[3]);
    assign rounded = {1'b0, window[ROUND_W-1:3]}
                   + {{(FRAC_W+1){1'b0}}, increment};
    // A rounded subnormal can become the smallest normal. A rounded normal
    // can carry into the next exponent.
    assign packed_exponent = pack_exponent
                           + $signed({{(SCALE_W-1){1'b0}}, rounded[FRAC_W+1]});
    assign exp_bits = packed_exponent[EXP_W-1:0] + BIAS[EXP_W-1:0];
    assign normal_result = rounded[FRAC_W+1] || rounded[FRAC_W];
    assign overflow = !is_zero && packed_exponent > EMAX;
    assign flags = {1'b0, overflow, !is_zero && !normal_result && discarded,
                    !is_zero && (overflow || discarded)};
    assign result = is_zero ? {pack_sign, {(EXP_W+FRAC_W){1'b0}}}
                  : overflow ? {pack_sign, {EXP_W{1'b1}}, {FRAC_W{1'b0}}}
                  : {pack_sign, normal_result ? exp_bits : {EXP_W{1'b0}},
                     rounded[FRAC_W+1] ? rounded[FRAC_W:1] : rounded[FRAC_W-1:0]};
endmodule
