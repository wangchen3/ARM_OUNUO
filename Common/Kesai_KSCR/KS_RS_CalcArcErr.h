/*
 * KS_RS_CalcArcErr.h
 *
 * 新增粗采样套色误差演算模块|2026.10.13 Yang.zj
 * 粗采样套色误差演算@本地监测用,不经过主站
 * 数据源:整圈粗采样(4000点/圈,7-bit),以iGateSa(当前色标波门地址)为锚点
 * 按色标间隔(20mm)推演各色标窗口,测位方法与老方法类似:
 * 窗口内找峰→多级阈值(0.5/0.25/0.75)→前后沿线性插值→色标特征位置(中线/沿)
 * 输出四个误差(单位:丝):
 *   1.单眼跟一色误差    当前色标与1色标都在T1数据里按距离开窗比较
 *   2.单眼跟前一色误差  当前色标与前一色标都在T1数据里比较
 *   3.双眼跟前一色误差  当前色标在T1、前一色标在T2(双通道错开一个色标间距)同窗口差分
 *   4.双眼间接跟一色误差 从当前色到1色逐级求跟前一色误差后累积(链式)
 * 说明:
 *   -粗采样每点=周长/4000(500mm周长约12.5丝),精度档位为监测级,不用于控制
 *   -不需要把粗采样预插值成精采样点数,亚点分辨率由阈值交点插值获得
 */
#ifndef KS_RS_CALCARCERR_H_
#define KS_RS_CALCARCERR_H_

#include "base.h"
#include "stdint.h"

//------------------------------------参数宏------------------------------------
#define KS_RSARC_ROUND_PTS			4000	//粗采样整圈点数@与采样配置的roundSamplePoint一致
#define KS_RSARC_MARK_INTERVAL_MM	20.0f	//色标间隔@mm|与系统MARK_INTERVAL/主站20.0一致
#define KS_RSARC_MAX_COLOR_NUM		16		//最大色标个数@与MAX_MARK_NUM一致
#define KS_RSARC_LOST				((int16_t)-32768)//丢失
#define KS_RSARC_MIN_AMPLITUDE		6.0f	//最小有效信号幅度@粗采样LSB(约0.24V)|现场可调
#define KS_RSARC_THRES_NUM			3		//阈值级数@老方法0.5/0.25/0.75
//打包开关@本头文件app.c与comm.c共同包含,两处可见:1=uiPeakValue_t1/t2上传四误差打包值,0=还原为原峰值上传
#define USE_RS_ERR_PACK  1

//------------------------------------数据结构------------------------------------
//单色标检测结果@全部为锚点相对坐标(回绕到-2000~2000)
typedef struct tagStRsMarkPos
{
	uint8_t	xValid;//找到色标标志
	float	rMidPos;//色标特征位置@中线或沿,锚点相对|粗采样点
	float	rFrontPos;//前沿位置
	float	rBackPos;//后沿位置
	float	rAmplitude;//信号有效幅度@LSB
}StRsMarkPos,*LP_StRsMarkPos;

//四个误差输出@[1..byColorIdCur]为有效下标,0号弃用|2026.10.13 Yang.zj
typedef struct tagStRsArcErrResult
{
	int16_t	iErr_V_SingleF1;	//单眼跟一色误差@丝
	int16_t	iErr_V_SinglePrev;	//单眼跟前一色误差@丝
	int16_t	iErr_V_DoublePrev;	//双眼跟前一色误差@丝
	int16_t	iErr_V_DoubleAccF1;	//双眼间接跟一色误差@丝@逐级累积
	int16_t	aiErr_V_DoubleChain[KS_RSARC_MAX_COLOR_NUM + 1];//逐级跟前一色误差@丝|[k]=k色对k-1色|2..cur有效
	uint8_t	abyChainValid[KS_RSARC_MAX_COLOR_NUM + 1];//逐级误差有效标志|[k]对应aiErr_V_DoubleChain[k]
	uint8_t	xDataUsed;//本次调用使用了有效数据标志@参数检查通过且完成测量
	//色标测量详情@调试观察用
	StRsMarkPos	astMark_T1[KS_RSARC_MAX_COLOR_NUM + 1];//T1数据各色标|单眼与VFOR双眼共用窗口
	StRsMarkPos	astMark_T2[KS_RSARC_MAX_COLOR_NUM + 1];//T2数据各窗口色标|双眼差分的另一路
}StRsArcErrResult,*LP_StRsArcErrResult;

//------------------------------------全局变量------------------------------------
extern StRsArcErrResult g_stRsArcErrResult;//粗采样误差演算结果@调试器/HMI可观察|2026.10.13 Yang.zj

//------------------------------------函数------------------------------------
/*
 * 粗采样套色误差演算主函数|2026.10.13 Yang.zj
 * 调用时机:整圈粗采样就绪(iRoundSampleFlag置位的新鲜数据)时,每圈一次
 * 数据通道:按bySignalSelect选择当前采样的RGB通道(低4位T1|高4位T2,0=R,1=G,2=B)
 * 基线:使用fBaseLine_T1/T2(基线计算链路维护)
 * 极性:按dwFlag_Ctl bit2/bit3,取法与精采样误差计算(KSCalcErrParamInter)一致
 * 双极性:按dwFlag_Ctl bit9,双极性数据在读点时RSDATADEAL转到0..255偏移域与基线同域|2026.10.15 Yang.zj
 * */
void KS_RS_CalcArcErr(
	StGlobalParam* i_pstStGlobalParam,//整机参数
	const uint8_t* i_pbyRsT1R,//整圈粗采样T1_R
	const uint8_t* i_pbyRsT2R,//整圈粗采样T2_R
	const uint8_t* i_pbyRsT1G,//整圈粗采样T1_G
	const uint8_t* i_pbyRsT2G,//整圈粗采样T2_G
	const uint8_t* i_pbyRsT1B,//整圈粗采样T1_B
	const uint8_t* i_pbyRsT2B);//整圈粗采样T2_B

//------------------------------------四误差两两打包@1丝/LSB|2026.10.14 Yang.zj------------------------------------
//打包格式:一个uint16装两个误差,每误差占8bit,高字节=跟一色类,低字节=跟前一色类
//  uiPeakValue_t1 = Pack(SingleF1, SinglePrev)   ←单眼两误差
//  uiPeakValue_t2 = Pack(DoubleAccF1, DoublePrev)←双眼两误差
//单误差8bit编码(offset binary,1丝/LSB):
//  raw = 钳位(err,-128..+126) + 128   →无失真表示-128..+126丝,粒度1丝
//  0xFF = 丢失(对应KS_RSARC_LOST=-32768)
//解码: err = (int16_t)raw - 128;  raw==0xFF按丢失处理
//量程说明:超出+126/-128钳位饱和(F1类误差随色数累积,多色大偏差工况可能饱和;
//  低字节跟前一色类为逐级误差不累积,不受影响)
//字节序说明:按移位定义高/低字节,与CPU端序无关;Modbus按16位寄存器读出后v>>8取高字节
//用法示例(最终传值由使用者自行接线@2026.10.14):
//  i_pstStPdu_Up_05->uiPeakValue_t1 = KS_RS_PackErrPair(i_pstStGlobalParam->iRsErr_V_SingleF1,
//                                                        i_pstStGlobalParam->iRsErr_V_SinglePrev);
//  i_pstStPdu_Up_05->uiPeakValue_t2 = KS_RS_PackErrPair(i_pstStGlobalParam->iRsErr_V_DoubleAccF1,
//                                                        i_pstStGlobalParam->iRsErr_V_DoublePrev);
//单误差编码为1字节@1丝/LSB|丢失0xFF|钳位±128丝|2026.10.14 Yang.zj
static inline uint8_t KS_RS_EncErr8(int16_t i_iErr)
{
	if (i_iErr == KS_RSARC_LOST)//丢失原样映射为0xFF
		return 0xFFu;
	if (i_iErr > 126)//正向钳位(+127编码让给0xFF丢失标志)
		return (uint8_t)(126 + 128);
	if (i_iErr < -128)//负向钳位
		return (uint8_t)(-128 + 128);
	return (uint8_t)(i_iErr + 128);//offset binary@1丝/LSB
}

//单误差解码@o_piErr返回丝值|返回1=有效,0=丢失|2026.10.14 Yang.zj
static inline uint8_t KS_RS_DecErr8(uint8_t i_byRaw, int16_t* o_piErr)
{
	if (i_byRaw == 0xFFu)//丢失标志
		return FALSE;
	*o_piErr = (int16_t)i_byRaw - 128;
	return TRUE;
}

//两误差打包为uint16@高字节=跟一色类,低字节=跟前一色类|2026.10.14 Yang.zj
static inline uint16_t KS_RS_PackErrPair(int16_t i_iErrHi, int16_t i_iErrLo)
{
	return ((uint16_t)KS_RS_EncErr8(i_iErrHi) << 8) | (uint16_t)KS_RS_EncErr8(i_iErrLo);
}

#endif /* KS_RS_CALCARCERR_H_ */
