// Compare two binary floats.
// Exactly one of result[3:0] = {unordered, greater, equal, less} is set.
// Zeros of either sign are equal. A NaN operand gives unordered. A quiet
// comparison (SIGNALING=0) raises invalid for a signaling NaN only, and a
// signaling comparison raises it for any NaN.
module fp_compare #(
    parameter integer EXP_W = 8,
    parameter integer FRAC_W = 7,
    parameter integer SIGNALING = 0,
    parameter integer LATENCY = 1
) (
    input wire clk,
    input wire rst,
    input wire s_valid,
    input wire [EXP_W+FRAC_W:0] a,
    input wire [EXP_W+FRAC_W:0] b,
    output wire m_valid,
    output wire [3:0] result,
    output wire [3:0] flags
);
    localparam integer MAG_W = EXP_W+FRAC_W;

    wire sign_a, sign_b, nan_a, nan_b, snan_a, snan_b, unordered, invalid;
    wire [MAG_W-1:0] mag_a, mag_b;
    wire both_zero, mag_less, mag_equal, less, equal;

    assign {sign_a, mag_a} = a;
    assign {sign_b, mag_b} = b;
    assign nan_a = (&mag_a[MAG_W-1:FRAC_W]) && (|mag_a[FRAC_W-1:0]);
    assign nan_b = (&mag_b[MAG_W-1:FRAC_W]) && (|mag_b[FRAC_W-1:0]);
    assign snan_a = nan_a && !mag_a[FRAC_W-1];
    assign snan_b = nan_b && !mag_b[FRAC_W-1];
    assign unordered = nan_a || nan_b;
    assign invalid = snan_a || snan_b || (SIGNALING != 0 && unordered);

    // The encoding orders magnitudes as unsigned integers.
    assign both_zero = !(|mag_a) && !(|mag_b);
    assign mag_less = mag_a < mag_b;
    assign mag_equal = mag_a == mag_b;
    assign equal = both_zero || (mag_equal && (sign_a == sign_b));
    assign less = !equal && ((sign_a && !sign_b)
                             || (!sign_a && !sign_b && mag_less)
                             || (sign_a && sign_b && !mag_less && !mag_equal));

    fp_delay #(.W(8), .LATENCY(LATENCY)) output_stage (
        .clk(clk), .rst(rst), .s_valid(s_valid),
        .s_data({unordered, !unordered && !equal && !less, !unordered && equal,
                 !unordered && less, invalid, 3'b000}),
        .m_valid(m_valid), .m_data({result,flags})
    );
endmodule
