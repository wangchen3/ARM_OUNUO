/*
 * ks_somefunc.h
 *
 *  Created on: Jul 25, 2025
 *      Author: 17500
 */

#ifndef KS_SOMEFUNC_H_
#define KS_SOMEFUNC_H_

//2025.7.25.155621|wei.n|+
#include "base.h"
#include "KesaiAPI.h"
#include "KS_FB_VISU.h"

//宏定义

/*
bit9:反馈脉冲数清零
bit10:脉冲输出标志，1：输出中
bit11:电机方向
bit12:速度模式时，高电平输出脉冲，低电平停止输出
bit13:位置模式时，上升沿开始输出脉冲，脉冲个数到达时停止输出
bit14:速度、位置模式 0：速度模式，1：位置模式
bit15:模块使能 0：脉冲输出无效，1：有效
*/
#define POSBAK_CLEAR			0x0200//(*反馈脉冲数清零*)
#define STEPDRIVE_DIR			0x0800//(*电机方向*)
#define SPEEDMODE_OUTCTL		0x1000//(*速度模式输出控制*)
#define POSMODE_OUTCTL			0x2000//(*位置模式输出控制*)
#define POSMODE					0x4000//(*默认为速度模式，有效为位置模式; 位置模式 速度模式选择，*)
#define AIMODULE_VALID			0x8000//(*模块使能*)
#define OUTTYPE_IO				0x55AA//按照io输出
#define OUTTYPE_PULSE			0xAA55//按照脉冲输出

#pragma pack(1)
// 滤波器结构体定义
typedef struct {
    float parUk[2];    // 输入寄存器: [0]=当前, [1]=上一次
    float parYk[2];    // 输出寄存器: [0]=当前, [1]=上一次
    float rWc;         // 截止频率 (rad/s)
    float rTs;         // 采样时间 (秒)
    float rAp;         // 通带衰减参数
} LowPassFilter,*LP_LowPassFilter;

#pragma pack()

//函数声明
//计算实际走的脉冲个数@累计输入的增量pulse
void KS_GetPulse_Act(WORD wPulse_Act_Rd,//(*读取到的脉冲数*)
					WORD* pwPulse_Act_Rd_Bak,//(*上个周期读到的脉冲数*)
					DINT* pdiPulse_Act);//(*实际走的脉冲数*)

//(*重新处理控制命令@因为位置模式有最大值的限制,这里将位置模式的控制拆分为先速度模式在位置模式输出控制*)
void KS_ReDealCtlCommand(Lp_StInkGrooveCtl i_pstStInkGrooveCtl,
							BYTE i_byPulseOutSts,//(*反馈的输出状态|=0 不输出|=1 输出@逻辑|=2反馈正在运行|=3异常|=255 准备写入@进入case*)
							//输出
							BYTE* i_pxPulseOutEn,//(*使能输出*)
							BYTE* i_pxMoveDir,//(*运动方向*)
							BYTE* i_pxPulseCtlMode,//(*控制模式|=false速度模式|=true 位置模式*)
							BYTE* i_pxVelMod_Run,//(*速度控制模式下|速度使能标志*)
							REAL* i_prVelMod_Vel,//(*速度控制模式下的速度*)
							WORD* i_pwPosMod_Pulse,//(*位置控制模式下的脉冲数*)
							BYTE* i_pxPosMod_InPos);//(*位置模式到位标志*)

//(*2025.2.19.105619 脉冲输出控制函数@主要针对1610模块以及新款16d驱动器io*)
//(*切换模式的话,需要取消使能|i_pbyOutSts^=3只有速度模式才会被写入*)
//有静态变量的函数不能多次被调用
INT KS_PulseOutCtl(BYTE i_xEn,//:BOOL;(*控制使能了*)
					BYTE i_xIOUsePulseOut,//IO使用脉冲输出@控制驱动器的io输出形式@主站通讯下来
					BYTE i_xClrPulse_Act_Rd,//:BOOL;(*清理实际的脉冲数*)
					BYTE i_byJudgeOutsts_WaitNum,//:BYTE:=10;(*等待周期数@超过该值强制清除输出中标志|时间=i_byJudgeOutsts_WaitNum*执行周期*)
					DWORD i_dwPulse_1r,//:DWORD;(*一圈的脉冲数*)
					BYTE i_xCtlMode,//:BOOL;(*控制模式@=false 速度模式|=true 位置模式*)
					BYTE i_xVelMod_Run,//:BOOL;(*速度模式下,启动运动标志@前提是状态机已经启动到了脉冲输出case*)
					BYTE i_xDir,//:BOOL;(*输出的方向@false=正向|=true 反向*)
//2025.6.16.191123  在stm32cube环境下这两个数会异常|问题未知,修改为word输入
					WORD i_wVel_Sa,//:REAL;(*起始速度@r/min*)
					WORD i_wVel,//l:REAL;(*速度值@速度模式 r/min*)
					INT i_iAccTime_ms,//:INT;(*加速时间@100*)(*ms*)
					WORD* i_pwPulse,//(*输出的脉冲个数-写入后就清零了@位置模式*)
					//状态输出
					WORD* i_pwPulse_Act_Rd,//获取的脉冲个数
					BYTE* i_xPulseOutting_Rd,//获取的脉冲输出中标志
					BYTE* i_pbyOutSts,//(*输出状态|=0 不输出|=1 输出@逻辑|=2反馈正在运行|=3异常|=255 准备写入@进入case*)
					BYTE* i_pxCtlMod_Cur,//(*当前控制模式@=false 速度模式|=true 位置模式*)
					DINT* i_pdiPluse_Act);//(*实际的脉冲数@开始的时候会清除*)

//IO控制信息写入@用于脉冲控制输出
void KS_IoCtlInfWr(BYTE xPulseOut,
				WORD wFre_Sa,//(*起始频率写入到模块或者驱动器的值*)
				WORD wFreq_Tar,//(*目标频率写入到模块或者驱动器的值*)
				WORD wAccSaToTar,//(*频率加速度写入到模块或者驱动器的值*)
				WORD wPulse_Pos,//(*脉冲数写入到模块或者驱动器的值*)
				WORD wCTLBit);//: WORD;(*控制位*)

//IO控制信息读取@用于脉冲控制时候才获取
void KS_IoCtlInfRd(BYTE xPulseOut,WORD* wPulse_Act_Rd,BYTE* xPulseOutting_Rd);



//声明
//低通滤波
void filter_init(LowPassFilter* filter, float initial_cutoff, float initial_Ap);
float filter_get_sampletime_ms(float dis_mm,float vel_mpm);
float filter_process(LP_LowPassFilter filter, float input,float cutoff_hz, float sampletime_ms);



#endif /* KS_SOMEFUNC_H_ */
