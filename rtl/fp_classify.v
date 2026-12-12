// Classify a binary float. Exactly one bit of result is set:
//   0 negative infinity   1 negative normal   2 negative subnormal   3 negative zero
//   4 positive zero       5 positive subnormal 6 positive normal     7 positive infinity
//   8 signaling NaN       9 quiet NaN
// Classification raises no exception, so there is no flags output.
module fp_classify #(
    parameter integer EXP_W = 8,
    parameter integer FRAC_W = 7,
    parameter integer LATENCY = 1
) (
    input wire clk,
    input wire rst,
    input wire s_valid,
    input wire [EXP_W+FRAC_W:0] a,
    output wire m_valid,
    output wire [9:0] result
);
    wire sign, exp_zero, exp_ones, frac_zero, nan, inf, zero, subnormal, normal;
    wire [EXP_W-1:0] exp_bits;
    wire [FRAC_W-1:0] frac;
    wire [9:0] class_bits;

    assign {sign, exp_bits, frac} = a;
    assign exp_zero = !(|exp_bits);
    assign exp_ones = &exp_bits;
    assign frac_zero = !(|frac);
    assign nan = exp_ones && !frac_zero;
    assign inf = exp_ones && frac_zero;
    assign zero = exp_zero && frac_zero;
    assign subnormal = exp_zero && !frac_zero;
    assign normal = !exp_zero && !exp_ones;
    assign class_bits = {nan && frac[FRAC_W-1], nan && !frac[FRAC_W-1],
                         !sign && inf, !sign && normal, !sign && subnormal, !sign && zero,
                         sign && zero, sign && subnormal, sign && normal, sign && inf};

    fp_delay #(.W(10), .LATENCY(LATENCY)) output_stage (
        .clk(clk), .rst(rst), .s_valid(s_valid), .s_data(class_bits),
        .m_valid(m_valid), .m_data(result)
    );
endmodule
