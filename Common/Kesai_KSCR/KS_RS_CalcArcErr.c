/*
 * KS_RS_CalcArcErr.c
 *
 * 新增粗采样套色误差演算模块|2026.10.13 Yang.zj
 * 粗采样套色误差演算@本地监测用,不经过主站
 * 详见KS_RS_CalcArcErr.h文件头说明
 */
#include "KS_RS_CalcArcErr.h"
#include <string.h>

//------------------------------------本地常量------------------------------------
//色标类型@与ks_arc_err_define.h保持一致,本地定义避免跨文件夹依赖
#ifndef MARK_TYPE_LINE
#define MARK_TYPE_LINE			1//矩形
#define MARK_TYPE_TRAPE_VFLP	2//梯形前沿
#define MARK_TYPE_TRAPE_VFLN	3//梯形前沿
#define MARK_TYPE_TRAPE_VBLP	4//梯形后沿
#define MARK_TPYE_TRAPE_VBLN	5//梯形后沿
#endif

//标记排列形式@与ks_arc_err_define.h保持一致
#ifndef MARK_ARRANGE_VFOR
#define MARK_ARRANGE_VFOR		1//纵顺
#define MARK_ARRANGE_VREV		2//纵逆
#endif

#define KS_RSARC_HALF_ROUND		2000//半圈点数@锚点相对坐标回绕用

//------------------------------------全局变量------------------------------------
StRsArcErrResult g_stRsArcErrResult;//粗采样误差演算结果|2026.10.13 Yang.zj

//------------------------------------内部函数------------------------------------
//索引回绕到0~3999|2026.10.13 Yang.zj
static int16_t KS_RS_WrapPt(int16_t iPt)
{
	while (iPt >= KS_RSARC_ROUND_PTS)
		iPt = (int16_t)(iPt - KS_RSARC_ROUND_PTS);
	while (iPt < 0)
		iPt = (int16_t)(iPt + KS_RSARC_ROUND_PTS);
	return iPt;
}

//锚点相对坐标回绕到(-2000,2000]|2026.10.13 Yang.zj
static float KS_RS_WrapHalf(float rVal)
{
	while (rVal >= (float)KS_RSARC_HALF_ROUND)
		rVal -= (float)KS_RSARC_ROUND_PTS;
	while (rVal < (float)(0 - KS_RSARC_HALF_ROUND))
		rVal += (float)KS_RSARC_ROUND_PTS;
	return rVal;
}

//读粗采样点@双极性(dwFlag_Ctl bit9)时byte内为int8,须RSDATADEAL((int8)v+128)转到0..255偏移域与基线同域|2026.10.15 Yang.zj
//修正:本模块此前漏做双极性转换,原始字节直接与转换域基线比较,波形跨零时测位错位(大误差根因)
static uint8_t KS_RS_ReadPt(const uint8_t* i_pbyData, int16_t iPt, uint8_t xBipolar)
{
	uint8_t byVal = i_pbyData[KS_RS_WrapPt(iPt)];
	if (xBipolar)//双极性处理@与KsRsDataDealEx/markDetection的RSDATADEAL一致
		byVal = (uint8_t)((int8_t)byVal + 128);
	return byVal;
}

//结果全部置丢失|2026.10.13 Yang.zj
static void KS_RS_InitResult(void)
{
	uint8_t byN;
	g_stRsArcErrResult.iErr_V_SingleF1 = KS_RSARC_LOST;
	g_stRsArcErrResult.iErr_V_SinglePrev = KS_RSARC_LOST;
	g_stRsArcErrResult.iErr_V_DoublePrev = KS_RSARC_LOST;
	g_stRsArcErrResult.iErr_V_DoubleAccF1 = KS_RSARC_LOST;
	g_stRsArcErrResult.xDataUsed = FALSE;
	for (byN = 0; byN <= KS_RSARC_MAX_COLOR_NUM; byN++)
	{
		g_stRsArcErrResult.aiErr_V_DoubleChain[byN] = KS_RSARC_LOST;
		g_stRsArcErrResult.abyChainValid[byN] = FALSE;
		memset(&g_stRsArcErrResult.astMark_T1[byN], 0, sizeof(StRsMarkPos));
		memset(&g_stRsArcErrResult.astMark_T2[byN], 0, sizeof(StRsMarkPos));
	}
}

/*
 * 粗采样窗口内测色标特征位置@核心方法与老方法类似|2026.10.13 Yang.zj
 * 窗口内找峰(极值)→多级阈值(0.5/0.25/0.75)→前后沿线性插值→按色标类型取中线或沿
 * 修正:iGateSa为波门起点语义,窗口=[iStartPt,iStartPt+uWinPt),峰和沿的搜索都框死在门内|2026.10.13 Yang.zj
 * 输出坐标为锚点相对坐标(回绕到-2000~2000),单位:粗采样点
 * 返回:1=找到 0=未找到(幅度不够或沿缺失)
 * */
static uint8_t KS_RS_FindMarkMid(
	const uint8_t* i_pbyData,//整圈粗采样数据(4000点)
	int16_t iStartPt,//搜索窗口起点@波门地址语义,窗口=[起点,起点+宽度),0-3999
	uint16_t uWinPt,//窗口宽度@点,用一个色标间隔
	float rBaseLine,//基线@采样值
	uint8_t xNegPolarity,//1=反信号(色标为下陷)|0=正信号
	uint8_t xBipolar,//双极性数据标志@1=byte内为int8,读点时转0..255偏移域|2026.10.15 Yang.zj
	uint8_t byMarkType,//色标类型
	int16_t iRefPt,//坐标参考点(锚点)
	LP_StRsMarkPos po_stMark)//输出
{
	//定义
	int16_t iOff, iPeakOff;
	float rVal, rPeakVal, rThr;
	float rY0, rY1;
	float rFrontOff = 0.0f, rBackOff = 0.0f;
	const float arRatio[KS_RSARC_THRES_NUM] = { 0.5f, 0.25f, 0.75f };//与老方法阈值顺序一致
	uint8_t i;
	uint8_t xFindFront, xFindBack;

	//初始化输出
	po_stMark->xValid = FALSE;
	po_stMark->rMidPos = 0.0f;
	po_stMark->rFrontPos = 0.0f;
	po_stMark->rBackPos = 0.0f;
	po_stMark->rAmplitude = 0.0f;

	if (i_pbyData == 0)
		return FALSE;

	//1.门内找峰@反信号取最小值,正信号取最大值(与老方法极值统计一致)|搜索框死在门内2026.10.13 Yang.zj
	rPeakVal = (float)KS_RS_ReadPt(i_pbyData, iStartPt, xBipolar);
	iPeakOff = 0;
	for (iOff = 0; iOff < (int16_t)uWinPt; iOff++)
	{
		rVal = (float)KS_RS_ReadPt(i_pbyData, (int16_t)(iStartPt + iOff), xBipolar);
		if (xNegPolarity)
		{
			if (rVal < rPeakVal)
			{
				rPeakVal = rVal;
				iPeakOff = iOff;
			}
		}
		else
		{
			if (rVal > rPeakVal)
			{
				rPeakVal = rVal;
				iPeakOff = iOff;
			}
		}
	}

	//2.有效幅度检查@粗采样7-bit,小信号直接判丢失
	po_stMark->rAmplitude = xNegPolarity ? (rBaseLine - rPeakVal) : (rPeakVal - rBaseLine);
	if (po_stMark->rAmplitude < KS_RSARC_MIN_AMPLITUDE)
		return FALSE;

	//3.多级阈值找前后沿(0.5→0.25→0.75,任一级前后沿都找到即使用)
	for (i = 0; i < KS_RSARC_THRES_NUM; i++)
	{
		rThr = xNegPolarity ?
			(rBaseLine - po_stMark->rAmplitude * arRatio[i]) :
			(rBaseLine + po_stMark->rAmplitude * arRatio[i]);

		//前沿:从峰往索引减小方向找首个跨入阈值下方的点@位置带线性插值|不越出门起点2026.10.13 Yang.zj
		xFindFront = FALSE;
		for (iOff = iPeakOff; iOff > 0; iOff--)
		{
			rY0 = (float)KS_RS_ReadPt(i_pbyData, (int16_t)(iStartPt + iOff - 1), xBipolar);
			rY1 = (float)KS_RS_ReadPt(i_pbyData, (int16_t)(iStartPt + iOff), xBipolar);
			if (xNegPolarity)
			{
				if (rY1 <= rThr && rY0 > rThr)
				{
					rFrontOff = (float)(iOff - 1) + (rThr - rY0) / (rY1 - rY0);
					xFindFront = TRUE;
					break;
				}
			}
			else
			{
				if (rY1 >= rThr && rY0 < rThr)
				{
					rFrontOff = (float)(iOff - 1) + (rThr - rY0) / (rY1 - rY0);
					xFindFront = TRUE;
					break;
				}
			}
		}

		//后沿:从峰往索引增大方向找首个回到阈值上方的点@位置带线性插值|不越出门终点2026.10.13 Yang.zj
		xFindBack = FALSE;
		for (iOff = iPeakOff; iOff < (int16_t)(uWinPt - 1u); iOff++)
		{
			rY0 = (float)KS_RS_ReadPt(i_pbyData, (int16_t)(iStartPt + iOff), xBipolar);
			rY1 = (float)KS_RS_ReadPt(i_pbyData, (int16_t)(iStartPt + iOff + 1), xBipolar);
			if (xNegPolarity)
			{
				if (rY0 <= rThr && rY1 > rThr)
				{
					rBackOff = (float)iOff + (rThr - rY0) / (rY1 - rY0);
					xFindBack = TRUE;
					break;
				}
			}
			else
			{
				if (rY0 >= rThr && rY1 < rThr)
				{
					rBackOff = (float)iOff + (rThr - rY0) / (rY1 - rY0);
					xFindBack = TRUE;
					break;
				}
			}
		}

		if (xFindFront && xFindBack)
		{
			//按色标类型取特征位置@矩形/三角取中线,梯形取对应沿(与老方法alrMidlinePos一致)
			if (byMarkType == MARK_TYPE_TRAPE_VFLP || byMarkType == MARK_TYPE_TRAPE_VFLN)
				po_stMark->rMidPos = rFrontOff;
			else if (byMarkType == MARK_TYPE_TRAPE_VBLP || byMarkType == MARK_TPYE_TRAPE_VBLN)
				po_stMark->rMidPos = rBackOff;
			else
				po_stMark->rMidPos = (rFrontOff + rBackOff) / 2.0f;

			//换算为锚点相对坐标
			po_stMark->rMidPos = KS_RS_WrapHalf((float)iStartPt + po_stMark->rMidPos - (float)iRefPt);
			po_stMark->rFrontPos = KS_RS_WrapHalf((float)iStartPt + rFrontOff - (float)iRefPt);
			po_stMark->rBackPos = KS_RS_WrapHalf((float)iStartPt + rBackOff - (float)iRefPt);
			po_stMark->xValid = TRUE;
			return TRUE;
		}
	}
	return FALSE;
}

//------------------------------------对外函数------------------------------------
//粗采样套色误差演算主函数@输出四个监测误差|2026.10.13 Yang.zj
void KS_RS_CalcArcErr(
	StGlobalParam* i_pstStGlobalParam,
	const uint8_t* i_pbyRsT1R,
	const uint8_t* i_pbyRsT2R,
	const uint8_t* i_pbyRsT1G,
	const uint8_t* i_pbyRsT2G,
	const uint8_t* i_pbyRsT1B,
	const uint8_t* i_pbyRsT2B)
{
	//定义
	uint8_t byCur, byK;
	uint8_t xNegT1, xNegT2, xVREV, xBipolar;
	uint8_t xT1Ok = FALSE;
	uint8_t xT2Ok = FALSE;
	uint8_t xAccOk = TRUE;//逐级累积是否全部有效
	int16_t iAnchor, iPitch, iStart, iDir;
	float rGirth, rPts2Si, rTmp;
	float rSum = 0.0f;
	const uint8_t* pbyT1 = 0;
	const uint8_t* pbyT2 = 0;

	//结果先全部置丢失
	KS_RS_InitResult();

	//1.参数与数据检查
	if (i_pstStGlobalParam == 0 || i_pbyRsT1R == 0 || i_pbyRsT2R == 0 ||
		i_pbyRsT1G == 0 || i_pbyRsT2G == 0 || i_pbyRsT1B == 0 || i_pbyRsT2B == 0)
		return;
	byCur = i_pstStGlobalParam->byColorIdCur;
	if (byCur < 2u || byCur > KS_RSARC_MAX_COLOR_NUM)//1色没有跟踪对象|超上限不支持
		return;
	if (i_pstStGlobalParam->byMarkArrangeModal != MARK_ARRANGE_VFOR &&
		i_pstStGlobalParam->byMarkArrangeModal != MARK_ARRANGE_VREV)//只处理纵排
		return;
	rGirth = i_pstStGlobalParam->rGirth_Sam;
	if (rGirth <= 0.0f)
		return;
	//色标间隔换算成粗采样点@20mm×4000÷周长(500mm周长约160点)
	iPitch = (int16_t)(KS_RSARC_MARK_INTERVAL_MM * (float)KS_RSARC_ROUND_PTS / rGirth + 0.5f);
	if (iPitch < 2)
		return;
	//每粗采样点对应的丝数@周长/4000×100
	rPts2Si = rGirth / (float)KS_RSARC_ROUND_PTS * 100.0f;
	//锚点=当前色标波门地址@所有窗口由它按标称间距推演
	iAnchor = KS_RS_WrapPt((int16_t)i_pstStGlobalParam->iGateSa);

	//2.选择当前采样的RGB通道数据(与FPGA通道切换一致:低4位T1|高4位T2,0=R,1=G,2=B)
	switch (i_pstStGlobalParam->bySignalSelect & 0x0Fu)
	{
	case 1u: pbyT1 = i_pbyRsT1G; break;
	case 2u: pbyT1 = i_pbyRsT1B; break;
	default: pbyT1 = i_pbyRsT1R; break;
	}
	switch ((i_pstStGlobalParam->bySignalSelect >> 4) & 0x0Fu)
	{
	case 1u: pbyT2 = i_pbyRsT2G; break;
	case 2u: pbyT2 = i_pbyRsT2B; break;
	default: pbyT2 = i_pbyRsT2R; break;
	}

	//3.极性@取法与精采样误差计算KSCalcErrParamInter保持一致
	if (i_pstStGlobalParam->xFlag_SlaveUseCmm_Pro)//Pro:控制位=1为反信号
	{
		xNegT1 = ((i_pstStGlobalParam->dwFlag_Ctl >> 2) & 0x01u) ? 1u : 0u;
		xNegT2 = ((i_pstStGlobalParam->dwFlag_Ctl >> 3) & 0x01u) ? 1u : 0u;
	}
	else//月光宝盒:控制位=1为正信号,正常(位=0)是反信号
	{
		xNegT1 = ((i_pstStGlobalParam->dwFlag_Ctl >> 2) & 0x01u) ? 0u : 1u;
		xNegT2 = ((i_pstStGlobalParam->dwFlag_Ctl >> 3) & 0x01u) ? 0u : 1u;
	}

	//双极性±10V电眼标志@取法与KsRsDataDealEx/主站ks_calc_arc_err一致(dwFlag_Ctl bit9)|2026.10.15 Yang.zj
	xBipolar = ((i_pstStGlobalParam->dwFlag_Ctl >> 9) & 0x01u) ? 1u : 0u;

	xVREV = (i_pstStGlobalParam->byMarkArrangeModal == MARK_ARRANGE_VREV) ? 1u : 0u;
	iDir = xVREV ? 1 : -1;//色序推演方向:顺序往索引减小方向回退,逆序往增大方向

	//4.T1数据测各色标@单眼两路误差和VFOR双眼共用这些窗口
	//波门起点语义:iGateSa为门起点,各色标门起点=锚点回退(cur-K)个色标间隔,窗口=[起点,起点+一个间距)|2026.10.13 Yang.zj
	xT1Ok = (i_pstStGlobalParam->fBaseLine_T1 > 0.0f) ? TRUE : FALSE;
	if (xT1Ok)
	{
		for (byK = 1; byK <= byCur; byK++)
		{
			iStart = KS_RS_WrapPt((int16_t)(iAnchor + iDir * (int16_t)(byCur - byK) * iPitch));
			KS_RS_FindMarkMid(pbyT1, iStart, (uint16_t)iPitch,
				i_pstStGlobalParam->fBaseLine_T1, xNegT1, xBipolar,
				i_pstStGlobalParam->byMarkTypeId, iAnchor,
				&g_stRsArcErrResult.astMark_T1[byK]);
		}
	}

	//5.T2数据测双眼差分的另一路@窗口与当前色窗口重合(起点语义2026.10.13 Yang.zj)
	//顺序:T2数据里色标比T1延后1个间隔→同门起点看到K-1色标
	//逆序:T2的K色标门起点在锚点+(cur-K+1)个间隔处,与T1的K-1色标门重合
	xT2Ok = (i_pstStGlobalParam->fBaseLine_T2 > 0.0f) ? TRUE : FALSE;
	if (xT2Ok)
	{
		for (byK = 2; byK <= byCur; byK++)
		{
			if (xVREV)
				iStart = KS_RS_WrapPt((int16_t)(iAnchor + (int16_t)(byCur - byK + 1u) * iPitch));
			else
				iStart = KS_RS_WrapPt((int16_t)(iAnchor - (int16_t)(byCur - byK) * iPitch));
			KS_RS_FindMarkMid(pbyT2, iStart, (uint16_t)iPitch,
				i_pstStGlobalParam->fBaseLine_T2, xNegT2, xBipolar,
				i_pstStGlobalParam->byMarkTypeId, iAnchor,
				&g_stRsArcErrResult.astMark_T2[byK]);
		}
	}

	//6.逐级跟前一色误差(双眼)@K色对K-1色,同窗口两路差分
	//窗口重合时两路标称位置相同,差值即误差,无需间距修正(双通道光路错位=1个色标间隔)
	if (xT1Ok && xT2Ok)
	{
		for (byK = 2; byK <= byCur; byK++)
		{
			uint8_t xOk = FALSE;
			if (!xVREV)//顺序:当前色(K)在T1,前一色(K-1)在T2
			{
				if (g_stRsArcErrResult.astMark_T1[byK].xValid && g_stRsArcErrResult.astMark_T2[byK].xValid)
				{
					rTmp = g_stRsArcErrResult.astMark_T1[byK].rMidPos -
						g_stRsArcErrResult.astMark_T2[byK].rMidPos;
					xOk = TRUE;
				}
			}
			else//逆序:当前色(K)在T2,前一色(K-1)在T1
			{
				if (g_stRsArcErrResult.astMark_T2[byK].xValid && g_stRsArcErrResult.astMark_T1[byK - 1u].xValid)
				{
					rTmp = g_stRsArcErrResult.astMark_T2[byK].rMidPos -
						g_stRsArcErrResult.astMark_T1[byK - 1u].rMidPos;
					xOk = TRUE;
				}
			}

			if (xOk)
			{
				g_stRsArcErrResult.aiErr_V_DoubleChain[byK] = (int16_t)(rTmp * rPts2Si);
				rSum += rTmp;//累积@数学上级联求和=当前色对1色的总偏差
			}
			else
			{
				g_stRsArcErrResult.aiErr_V_DoubleChain[byK] = KS_RSARC_LOST;
				xAccOk = FALSE;
			}
			g_stRsArcErrResult.abyChainValid[byK] = xOk;
		}
	}

	//7.四个误差输出
	//7.1单眼跟一色:T1数据里当前色标与1色标位置差减标称距离
	if (xT1Ok && g_stRsArcErrResult.astMark_T1[byCur].xValid && g_stRsArcErrResult.astMark_T1[1].xValid)
	{
		rTmp = (g_stRsArcErrResult.astMark_T1[byCur].rMidPos - g_stRsArcErrResult.astMark_T1[1].rMidPos) +
			(float)iDir * (float)(byCur - 1u) * (float)iPitch;
		g_stRsArcErrResult.iErr_V_SingleF1 = (int16_t)(rTmp * rPts2Si);
	}

	//7.2单眼跟前一色:T1数据里当前色标与前一色标位置差减标称间距
	if (xT1Ok && g_stRsArcErrResult.astMark_T1[byCur].xValid && g_stRsArcErrResult.astMark_T1[byCur - 1u].xValid)
	{
		rTmp = (g_stRsArcErrResult.astMark_T1[byCur].rMidPos - g_stRsArcErrResult.astMark_T1[byCur - 1u].rMidPos) +
			(float)iDir * (float)iPitch;
		g_stRsArcErrResult.iErr_V_SinglePrev = (int16_t)(rTmp * rPts2Si);
	}

	//7.3双眼跟前一色:最后一级链误差(当前色对前一色)
	if (byCur >= 2u && g_stRsArcErrResult.abyChainValid[byCur])
		g_stRsArcErrResult.iErr_V_DoublePrev = g_stRsArcErrResult.aiErr_V_DoubleChain[byCur];

	//7.4双眼间接跟一色:逐级累积(任一级丢失则整体丢失)
	if (xT1Ok && xT2Ok && xAccOk)
		g_stRsArcErrResult.iErr_V_DoubleAccF1 = (int16_t)(rSum * rPts2Si);

	g_stRsArcErrResult.xDataUsed = TRUE;//参数检查通过且已执行测量
}
