// Delay a payload and its valid bit by LATENCY register banks.
module fp_delay #(
    parameter integer W = 1,
    parameter integer LATENCY = 1
) (
    input wire clk,
    input wire rst,
    input wire s_valid,
    input wire [W-1:0] s_data,
    output wire m_valid,
    output wire [W-1:0] m_data
);
    wire [W-1:0] data_pipe [0:LATENCY];
    wire [LATENCY:0] valid_pipe;
    wire unused_clk;
    genvar i;

    // A combinational instance does not sample the clock.
    assign unused_clk = clk;
    assign data_pipe[0] = s_data;
    assign valid_pipe[0] = s_valid && !rst;
    assign m_data = data_pipe[LATENCY];
    assign m_valid = valid_pipe[LATENCY];

    generate
        for (i = 0; i < LATENCY; i = i+1) begin : stage
            fp_delay_stage #(.W(W)) stage_reg (
                .clk(clk), .rst(rst), .s_valid(valid_pipe[i]), .s_data(data_pipe[i]),
                .m_valid(valid_pipe[i+1]), .m_data(data_pipe[i+1])
            );
        end
    endgenerate
endmodule
