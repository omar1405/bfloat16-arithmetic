// Pack a finite magnitude using round to nearest, ties to even.
// exp_top is the unbiased exponent associated with bit IN_W-1 of magnitude.
module fp_round #(
    parameter integer EXP_W = 8,
    parameter integer FRAC_W = 23,
    parameter integer IN_W = 16,
    parameter integer SCALE_W = EXP_W + 3
) (
    input wire sign,
    input wire [IN_W-1:0] magnitude,
    input wire signed [SCALE_W-1:0] exp_top,
    output wire [EXP_W+FRAC_W:0] result,
    output wire [3:0] flags
);
    localparam integer ROUND_W = FRAC_W + 4;
    localparam integer NORM_W = IN_W < ROUND_W ? ROUND_W : IN_W;
    localparam integer COUNT_W = $clog2(NORM_W);
    localparam signed [SCALE_W-1:0] BIAS = (1 << (EXP_W-1)) - 1;
    localparam signed [SCALE_W-1:0] EMIN = 1 - BIAS;
    localparam signed [SCALE_W-1:0] EMAX = BIAS;
    wire [NORM_W-1:0] padded, normalized, gradual;
    wire [COUNT_W-1:0] leading_zeros;
    wire signed [SCALE_W-1:0] exponent, sub_shift, packed_exponent;
    wire [ROUND_W-1:0] window;
    wire [FRAC_W+1:0] rounded;
    wire increment, discarded, normal_result, overflow, is_zero;
    wire [EXP_W-1:0] exp_bits;

    assign padded = {magnitude, {(NORM_W-IN_W){1'b0}}};
    fp_normalize #(.W(NORM_W)) normalize (
        .value(padded), .normalized(normalized), .distance(leading_zeros)
    );
    assign exponent = exp_top - $signed({{(SCALE_W-COUNT_W){1'b0}}, leading_zeros});
    assign sub_shift = exponent < EMIN ? EMIN - exponent : {SCALE_W{1'b0}};
    fp_shift_right_jam #(.W(NORM_W), .SHIFT_W(SCALE_W)) denormalize (
        .value(normalized), .distance(sub_shift), .shifted(gradual)
    );

    generate
        if (NORM_W == ROUND_W) begin : full_window
            assign window = gradual;
        end else begin : short_window
            assign window = {gradual[NORM_W-1:NORM_W-ROUND_W+1],
                             |gradual[NORM_W-ROUND_W:0]};
        end
    endgenerate

    assign discarded = |window[2:0];
    assign increment = window[2] && (window[1] || window[0] || window[3]);
    assign rounded = {1'b0, window[ROUND_W-1:3]}
                   + {{(FRAC_W+1){1'b0}}, increment};
    // A rounded subnormal can become the smallest normal. A rounded normal
    // can carry into the next exponent.
    assign packed_exponent = (exponent < EMIN ? EMIN : exponent)
                           + $signed({{(SCALE_W-1){1'b0}}, rounded[FRAC_W+1]});
    assign exp_bits = packed_exponent[EXP_W-1:0] + BIAS[EXP_W-1:0];
    assign normal_result = rounded[FRAC_W+1] || rounded[FRAC_W];
    assign is_zero = !(|magnitude);
    assign overflow = !is_zero && packed_exponent > EMAX;
    assign flags = {1'b0, overflow, !is_zero && !normal_result && discarded,
                    !is_zero && (overflow || discarded)};
    assign result = is_zero ? {sign, {(EXP_W+FRAC_W){1'b0}}}
                  : overflow ? {sign, {EXP_W{1'b1}}, {FRAC_W{1'b0}}}
                  : {sign, normal_result ? exp_bits : {EXP_W{1'b0}},
                     rounded[FRAC_W+1] ? rounded[FRAC_W:1] : rounded[FRAC_W-1:0]};
endmodule
