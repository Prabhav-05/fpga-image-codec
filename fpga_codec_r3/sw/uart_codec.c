#include <stdint.h>

#include "xil_io.h"
#include "xparameters.h"
#include "xuartps.h"
#include "xtime_l.h"

#define MAILBOX_COMMAND 0x41200000U
#define MAILBOX_REPLY   (MAILBOX_COMMAND + 8U)
#define ACK             (1U << 31)
#define COMMAND_ERROR   (1U << 30)
#define CODEC_BUSY      (1U << 29)
#define CODEC_DONE      (1U << 28)
#define CODEC_ERROR     ((1U << 27) | (1U << 26))
#define PIXELS          65536U
#define UART_BAUD       115200U
#define RETURN_IMAGE    1U
#define BOARD_QUALITY   0xFFU   /* quality byte: use the board's SW[1:0] */

enum { WRITE_PIXEL, READ_PIXEL, START_IMAGE, READ_STATUS };
enum { OK, BAD_HEADER, UPLOAD_ERROR, RUN_ERROR, READ_ERROR };

static UINTPTR uart_base;
static uint8_t image[PIXELS];

static int elapsed(XTime start, unsigned seconds)
{
    XTime now;
    XTime_GetTime(&now);
    return now - start >= (XTime)COUNTS_PER_SECOND * seconds;
}

static int receive(uint8_t *byte)
{
    XTime start;
    XTime_GetTime(&start);
    while (!XUartPs_IsReceiveData(uart_base))
        if (elapsed(start, 3))
            return 0;
    *byte = XUartPs_RecvByte(uart_base);
    return 1;
}

static void send_byte(uint8_t byte)
{
    XUartPs_SendByte(uart_base, byte);
}

/* Header: magic, status, flags, quality level used (0-3), 0, word count.
 * 'ZR01' answers a PC request; 'ZB01' is sent unprompted after a run the
 * board started itself (SW[1:0] moved or BTNC pressed). */
static void send_message_header(char kind, uint8_t status, uint8_t flags,
                                uint8_t quality, uint32_t nwords)
{
    unsigned i;
    send_byte('Z');
    send_byte((uint8_t)kind);
    send_byte('0');
    send_byte('1');
    send_byte(status);
    send_byte(flags);
    send_byte(quality);
    send_byte(0);
    for (i = 0; i < 4; ++i)
        send_byte((uint8_t)(nwords >> (8 * i)));
}

static void send_header(uint8_t status, uint8_t flags, uint8_t quality, uint32_t nwords)
{
    send_message_header('R', status, flags, quality, nwords);
}

static int command(unsigned op, uint32_t address, uint8_t byte, uint32_t *reply)
{
    XTime start;
    uint32_t toggle = (Xil_In32(MAILBOX_REPLY) ^ ACK) & ACK;
    Xil_Out32(MAILBOX_COMMAND, toggle | (op << 29) | (address << 8) | byte);
    XTime_GetTime(&start);
    do {
        *reply = Xil_In32(MAILBOX_REPLY);
        if ((*reply & ACK) == toggle)
            return !(*reply & COMMAND_ERROR);
    } while (!elapsed(start, 1));
    return 0;
}

/* A run the board started itself has just finished: read the
 * reconstruction back and push it to the PC as a 'ZB01' message. */
static void push_board_run(void)
{
    uint32_t reply = Xil_In32(MAILBOX_REPLY), nwords, address;
    uint8_t level;

    if ((reply & CODEC_BUSY) || !(reply & CODEC_DONE) || (reply & CODEC_ERROR))
        return;
    nwords = (reply >> 8) & 0x1FFFFU;
    if (!command(READ_STATUS, 0, 0, &reply))
        return;
    level = (uint8_t)(reply & 3U);
    /* Buffer the whole frame first. If the switches move again, the next
     * run makes a READ_PIXEL fail and this frame is dropped; the newer run
     * is pushed when it finishes. */
    for (address = 0; address < PIXELS; ++address) {
        if (!command(READ_PIXEL, address, 0, &reply))
            return;
        image[address] = (uint8_t)reply;
    }
    if (Xil_In32(MAILBOX_REPLY) & CODEC_BUSY)
        return;
    send_message_header('B', OK, RETURN_IMAGE, level, nwords);
    for (address = 0; address < PIXELS; ++address)
        send_byte(image[address]);
}

/* Wait for a PC request. While idle, any codec run must have been started
 * from the board, so its result is pushed to the PC when it completes. */
static void wait_for_request(void)
{
    static const uint8_t magic[] = {'Z', 'C', '0', '1'};
    unsigned matched = 0;
    int was_busy = (Xil_In32(MAILBOX_REPLY) & CODEC_BUSY) != 0;
    uint8_t byte;
    while (matched != sizeof(magic)) {
        if (XUartPs_IsReceiveData(uart_base)) {
            byte = XUartPs_RecvByte(uart_base);
            if (byte == magic[matched])
                ++matched;
            else
                matched = byte == magic[0];
            continue;
        }
        if (Xil_In32(MAILBOX_REPLY) & CODEC_BUSY) {
            was_busy = 1;
        } else if (was_busy) {
            was_busy = 0;
            push_board_run();
            was_busy = (Xil_In32(MAILBOX_REPLY) & CODEC_BUSY) != 0;
        }
    }
}

static void process_image(void)
{
    uint8_t header[4];
    uint32_t address, reply, nwords;
    XTime start;
    unsigned i;

    for (i = 0; i < sizeof(header); ++i)
        if (!receive(&header[i]))
            return;
    if ((header[0] >= 4 && header[0] != BOARD_QUALITY) ||
        (header[1] & ~RETURN_IMAGE) || header[2] || header[3]) {
        send_header(BAD_HEADER, 0, 0, 0);
        return;
    }

    /* Drain the UART before waiting for any PL mailbox acknowledgements. */
    for (address = 0; address < PIXELS; ++address)
        if (!receive(&image[address]))
            return;

    for (address = 0; address < PIXELS; ++address) {
        if (!command(WRITE_PIXEL, address, image[address], &reply)) {
            send_header(UPLOAD_ERROR, 0, 0, 0);
            return;
        }
    }
    if (!command(START_IMAGE, 0, header[0], &reply)) {
        send_header(RUN_ERROR, 0, 0, 0);
        return;
    }
    XTime_GetTime(&start);
    while (reply & CODEC_BUSY) {
        if (elapsed(start, 1)) {
            send_header(RUN_ERROR, 0, 0, 0);
            return;
        }
        reply = Xil_In32(MAILBOX_REPLY);
    }
    if (!(reply & CODEC_DONE) || (reply & CODEC_ERROR)) {
        send_header(RUN_ERROR, 0, 0, 0);
        return;
    }

    nwords = (reply >> 8) & 0x1FFFFU;
    /* READ_STATUS returns the level the codec actually ran at. */
    if (!command(READ_STATUS, 0, 0, &reply)) {
        send_header(RUN_ERROR, 0, 0, 0);
        return;
    }
    send_header(OK, header[1], (uint8_t)(reply & 3U), nwords);
    if (header[1] & RETURN_IMAGE) {
        for (address = 0; address < PIXELS; ++address) {
            if (!command(READ_PIXEL, address, 0, &reply))
                return;  /* The host detects a truncated response. */
            send_byte((uint8_t)reply);
        }
    }
}

int main(void)
{
    XUartPs uart;
    XUartPs_Config *config = XUartPs_LookupConfig(XPAR_PS7_UART_1_DEVICE_ID);
    if (!config || XUartPs_CfgInitialize(&uart, config, config->BaseAddress) != XST_SUCCESS ||
        XUartPs_SetBaudRate(&uart, UART_BAUD) != XST_SUCCESS)
        return 1;

    XUartPs_SetOperMode(&uart, XUARTPS_OPER_MODE_NORMAL);
    uart_base = config->BaseAddress;
    for (;;) {
        wait_for_request();
        process_image();
    }
}
