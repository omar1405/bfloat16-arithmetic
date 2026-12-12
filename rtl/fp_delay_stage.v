// A single register bank. Reset clears valid and leaves payload unspecified.
module fp_delay_stage #(
    parameter integer W = 1
) (
    input wire clk,
    input wire rst,
    input wire s_valid,
    input wire [W-1:0] s_data,
    output reg m_valid,
    output reg [W-1:0] m_data
);
    always @(posedge clk) begin
        m_valid <= !rst && s_valid;
        m_data <= s_data;
    end
endmodule
