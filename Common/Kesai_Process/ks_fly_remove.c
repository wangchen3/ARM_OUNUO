/*
 * ks_fly_remove.c
 *
 *  新飞点剔除(在线严格因果版): 飞点剔除.py FlyRemover 的C移植
 *  设计要点(详见 飞点剔除_算法说明.md):
 *    1.严格因果:第i帧输出只依赖第1..i帧,无任何回溯改写,可直接用于实时;
 *    2.量纲无关免调参:所有门限都是"σ的倍数"或"帧数",代码内无带单位的绝对值;
 *    3.参照=可信历史(只收真实测量)的Theil-Sen趋势带:斜坡上外推即预测(新息≈0),
 *      中位数类估计飞点拉不动;
 *    4.σ=可信值相邻差分的MAD(1.4826/√2归一),差分天然消掉趋势与电平;
 *    5.双门槛迟滞:外门槛Kσ(强异常),回归门槛0.5Kσ(回到原趋势),两门之间暂缓;
 *    6.阶跃确认只重建参照不动锁存:飞点串无论多宽都污染不了输出,真阶跃约3~4帧跟上;
 *    7.振荡自愈:门过紧/信号大幅摆动时用含被拒帧的全幅MAD把门撑回,防"越剔越紧"死亡螺旋;
 *    8.替换值不回灌任何统计(历史只信真实测量)。
 *  本模块为纯计算模块,不依赖HAL,仅主循环调用(每版辊一圈一帧,帧间隔50~500ms,
 *  单帧运算为≤36元中位数级别,耗时数十微秒)|Yang.zj+用于新飞点检测 2026.10.24.174039
 */

#include <string.h>
#include <math.h>
#include "ks_fly_remove.h"

/* ---------------- 参数(默认值即泛用值,一般不改) ---------------- */
/* 对应 飞点剔除.py 头部常量|Yang.zj+用于新飞点检测 2026.10.24.174039 */
#define KS_FLY_TRUST_WIN	9	/* 趋势窗:Theil-Sen用最近N个可信点 */
#define KS_FLY_NOISE_WIN	31	/* 噪声窗:差分σ用最近N个可信值 */
#define KS_FLY_DIFF_MIN		8	/* 差分数不足N不用MAD(3~7个时统计涨落±50%会引发越剔越紧螺旋) */
#define KS_FLY_SIG_PROV		2.0f	/* 暖机σ倍数:σ=倍数×已有差分的中位绝对值(尺度自举,量纲无关) */
#define KS_FLY_K			5.0f	/* 外门槛倍数:T_out=K×σ(调小如3更严格,能抓更浅的飞点但边界判定变多) */
#define KS_FLY_RET_FRAC		0.5f	/* 回归门槛=该比例×外门槛(文档5σ/2.5σ) */
#define KS_FLY_STEP_CONFIRM	2	/* 阶跃确认:连续强超门满N帧判阶跃 */
#define KS_FLY_QUAR_N		1	/* 阶跃确认后的观察帧数(过门进历史但不接管输出/锁存) */
#define KS_FLY_HOLD_MAX		3	/* 迟滞带内暂缓上限:连续暂缓满N帧按正常值吸收(暂缓≠剔除) */
#define KS_FLY_OSC_WIN		64	/* 振荡自愈:统计近N帧"判非好"占比 */
#define KS_FLY_OSC_IN		0.25f	/* 振荡模式进入门限:占比>25% */
#define KS_FLY_OSC_OUT		0.10f	/* 振荡模式退出门限:占比<10% */
#define KS_FLY_MAD_C		1.4826f	/* MAD→正态标准差一致性系数 */
#define KS_FLY_SQRT2		1.414213562f	/* √2:Var(差分)=2σ²的归一 */
#define KS_FLY_EPS			1e-12f	/* σ=0保护(完全恒定信号上任一偏差即异常,属正确行为) */

/* ---------------- 剔除器状态(逐项对应 FlyRemover 类成员) ---------------- */
typedef struct{
	float		afHistVal[KS_FLY_NOISE_WIN];	/* 可信历史值:只有真实测量进(好点/观察帧),飞点/暂缓帧不进 */
	uint32_t	auiHistIdx[KS_FLY_NOISE_WIN];	/* 各历史点帧号(内部稠密计数,严格递增) */
	uint16_t	uwHistCnt;						/* 历史点数(≤31) */
	uint8_t		xStarted;						/* 启动态:前2帧无条件采信;阶跃重建历史≠重启,此标志不回退 */
	float		fLatch;							/* 锁存:最近好值,飞点替换用它;只被好帧更新 */
	uint8_t		xLatchValid;					/* 锁存有效性(上电后首个好帧前无效) */
	float		fSigma;							/* 差分MAD的σ估计;配合xSigmaValid使用 */
	uint8_t		xSigmaValid;					/* σ已估出标志(未估出时用暖机σ);阶跃只换电平不换噪声,σ跨阶跃沿用 */
	int16_t		iConsec;						/* 连续强超门计数(阶跃确认用) */
	int16_t		iQuar;							/* 阶跃确认后的观察帧余数 */
	int16_t		iHold;							/* 候选期暂缓计数 */
	uint8_t		abyJudged[KS_FLY_OSC_WIN];		/* 近64帧"是否判非好"记录(振荡自愈检测用) */
	uint16_t	uwJudgedCnt;
	float		afAllDev[16];					/* 近16帧|新值-带中心|(含被拒帧,振荡模式估幅用) */
	uint16_t	uwAllDevCnt;
	uint8_t		xOscOn;							/* 振荡模式开关(生效时门放宽到全幅MAD) */
	uint32_t	uiIdxNext;						/* 下一帧帧号(内部稠密递增,丢失帧不占号) */
}KsFlyRemover;

/* ---------------- 中位数运算的暂存区(仅主循环单线程调用,非重入) ----------------
 * 合计约364字节BSS,避免占用任务栈|Yang.zj+用于新飞点检测 2026.10.24.174039 */
static float s_afSlope[KS_FLY_TRUST_WIN * (KS_FLY_TRUST_WIN - 1) / 2];	/* Theil-Sen两两斜率(9点36对) */
static float s_afExt[KS_FLY_TRUST_WIN];		/* 趋势带:外推值/水平值的中位数暂存 */
static float s_afDiff[KS_FLY_NOISE_WIN - 1];	/* 可信历史相邻差分(≤30个) */
static float s_afDev[16];					/* 全幅偏差中位数暂存(振荡模式) */

/* 纵向/横向各一个实例,上电零初始化即为复位态|Yang.zj+用于新飞点检测 2026.10.24.174039 */
static KsFlyRemover s_stFlyV;
static KsFlyRemover s_stFlyH;

/* ---------------- 内部工具 ---------------- */

/* 中位数:与Python statistics.median语义一致——奇数取正中,偶数取中间两值的平均
 * (插入排序会打乱入参缓冲区,窗口≤36,代价可忽略)|Yang.zj+用于新飞点检测 2026.10.24.174039 */
static float ks_fly_median(float *afBuf, int iCnt)
{
	int i, j;
	float fTmp;

	if (iCnt <= 0)
		return 0.0f;
	for (i = 1; i < iCnt; i++)		/* 插入排序 */
	{
		fTmp = afBuf[i];
		for (j = i - 1; j >= 0 && afBuf[j] > fTmp; j--)
			afBuf[j + 1] = afBuf[j];
		afBuf[j + 1] = fTmp;
	}
	if (iCnt & 1)
		return afBuf[iCnt / 2];
	return (afBuf[iCnt / 2 - 1] + afBuf[iCnt / 2]) * 0.5f;
}

/* 趋势带:取可信历史最近≤KS_FLY_TRUST_WIN个点→允许带[*o_pfA,*o_pfB]
 * v=两两斜率中位数(Theil-Sen,个别坏点影响不了它)
 * P=各点按v外推到当前帧的中位数(外推预测),L=这N个点的中位水平
 * 允许带=[min(P,L),max(P,L)]:斜坡上外推即预测(新息≈0,斜坡不需要特殊处理),
 * 真实突跳后的弯曲回落值通常落在P与L之间,不会被误判|Yang.zj+用于新飞点检测 2026.10.24.174039 */
static void ks_fly_band(const KsFlyRemover *pst, uint32_t uiIdx, float *o_pfA, float *o_pfB)
{
	int i, j, n, m;
	float fV, fP, fL;
	const float *pfV;
	const uint32_t *puI;

	n = (pst->uwHistCnt < KS_FLY_TRUST_WIN) ? pst->uwHistCnt : KS_FLY_TRUST_WIN;
	pfV = &pst->afHistVal[pst->uwHistCnt - n];	/* 最近n个可信点在数组末尾 */
	puI = &pst->auiHistIdx[pst->uwHistCnt - n];
	if (n <= 1)	/* 阶跃重建后的单点历史:带退化为该点 */
	{
		*o_pfA = *o_pfB = pfV[0];
		return;
	}
	m = 0;
	for (i = 0; i < n; i++)
	{
		for (j = i + 1; j < n; j++)
		{
			uint32_t uiDt = puI[j] - puI[i];	/* 帧号严格递增,dt>0 */
			if (uiDt > 0)
			{
				/* 帧号差先在整数域算好再转float,避免大帧号下float相对精度损失|Yang.zj+用于新飞点检测 2026.10.24.174039 */
				s_afSlope[m++] = (pfV[j] - pfV[i]) / (float)(int32_t)uiDt;
			}
		}
	}
	fV = (m > 0) ? ks_fly_median(s_afSlope, m) : 0.0f;
	for (i = 0; i < n; i++)
		s_afExt[i] = pfV[i] + fV * (float)(int32_t)(uiIdx - puI[i]);
	fP = ks_fly_median(s_afExt, n);		/* 外推预测P */
	for (i = 0; i < n; i++)
		s_afExt[i] = pfV[i];
	fL = ks_fly_median(s_afExt, n);		/* 近期水平L */
	if (fP < fL)
	{
		*o_pfA = fP;
		*o_pfB = fL;
	}
	else
	{
		*o_pfA = fL;
		*o_pfB = fP;
	}
}

/* 值进可信历史并刷新差分σ(只有真实测量进历史——飞点/暂缓帧不进)
 * 满窗丢最旧;差分攒满KS_FLY_DIFF_MIN个才启用MAD估计σ(σ=1.4826/√2×MAD,
 * 对σ的下限保护防恒定信号除零)|Yang.zj+用于新飞点检测 2026.10.24.174039 */
static void ks_fly_push(KsFlyRemover *pst, uint32_t uiIdx, float fX)
{
	int i, m;
	float fMed;

	if (pst->uwHistCnt >= KS_FLY_NOISE_WIN)
	{
		memmove(pst->afHistVal, &pst->afHistVal[1], (KS_FLY_NOISE_WIN - 1) * sizeof(float));
		memmove(pst->auiHistIdx, &pst->auiHistIdx[1], (KS_FLY_NOISE_WIN - 1) * sizeof(uint32_t));
		pst->uwHistCnt = KS_FLY_NOISE_WIN - 1;
	}
	pst->afHistVal[pst->uwHistCnt] = fX;
	pst->auiHistIdx[pst->uwHistCnt] = uiIdx;
	pst->uwHistCnt++;

	m = pst->uwHistCnt - 1;		/* 相邻差分个数 */
	if (m >= KS_FLY_DIFF_MIN)
	{
		for (i = 0; i < m; i++)
			s_afDiff[i] = pst->afHistVal[i + 1] - pst->afHistVal[i];
		fMed = ks_fly_median(s_afDiff, m);
		for (i = 0; i < m; i++)
			s_afDiff[i] = fabsf(s_afDiff[i] - fMed);
		fMed = (KS_FLY_MAD_C / KS_FLY_SQRT2) * ks_fly_median(s_afDiff, m);
		pst->fSigma = (fMed > KS_FLY_EPS) ? fMed : KS_FLY_EPS;
		pst->xSigmaValid = 1;
	}
}

/* 好点处理:进可信历史,更新锁存,原值输出,流程计数器清零|Yang.zj+用于新飞点检测 2026.10.24.174039 */
static float ks_fly_good(KsFlyRemover *pst, uint32_t uiIdx, float fX)
{
	ks_fly_push(pst, uiIdx, fX);
	pst->fLatch = fX;
	pst->xLatchValid = 1;
	pst->iConsec = 0;
	pst->iHold = 0;
	return fX;
}

/* 帧末记账1:本帧"是否判非好"记入64帧窗(振荡自愈检测用)|Yang.zj+用于新飞点检测 2026.10.24.174039 */
static void ks_fly_note_judged(KsFlyRemover *pst, uint8_t xNotGood)
{
	if (pst->uwJudgedCnt >= KS_FLY_OSC_WIN)
	{
		memmove(pst->abyJudged, &pst->abyJudged[1], KS_FLY_OSC_WIN - 1);
		pst->uwJudgedCnt = KS_FLY_OSC_WIN - 1;
	}
	pst->abyJudged[pst->uwJudgedCnt++] = xNotGood;
}

/* 帧末记账2:|新值-带中心|记入16帧窗(振荡模式估幅用,含被拒帧)|Yang.zj+用于新飞点检测 2026.10.24.174039 */
static void ks_fly_note_alldev(KsFlyRemover *pst, float fDev)
{
	if (pst->uwAllDevCnt >= 16)
	{
		memmove(pst->afAllDev, &pst->afAllDev[1], 15 * sizeof(float));
		pst->uwAllDevCnt = 15;
	}
	pst->afAllDev[pst->uwAllDevCnt++] = fDev;
}

/* ---------------- 核心:逐帧处理(严格对应 FlyRemover.feed) ----------------
 * 喂入一帧原始误差,返回剔除后输出值(好点原值/飞点暂缓为锁存值)
 * 丢失帧(-32768)不要喂进来:调用侧跳过(状态自然保持),由外层原样上报-32768——
 * 丢失是"没测到",没有测量可言,不用锁存占位|Yang.zj+用于新飞点检测 2026.10.24.174039 */
static float ks_fly_feed(KsFlyRemover *pst, float fX, uint8_t *o_byJudge)
{
	uint32_t uiIdx;
	float fA, fB, fD, fSigma, fTOut, fTRet, fOut, fRatio, fTmp;
	uint8_t byJudge = KS_FLY_JUDGE_GOOD;
	int i, m, iSum;

	if (pst->xStarted == 0)
	{
		/* 启动期:前2帧无条件采信(凑第1个相邻差分,为暖机σ提供尺度种子;
		 * 启动期不保证剔坏点。xStarted是独立标志——阶跃确认重建历史不是重启,
		 * 不会回到本分支,否则重建后的观察帧会被"无条件采信"绕过导致锁存被飞点污染)
		 * |Yang.zj+用于新飞点检测 2026.10.24.174039 */
		uiIdx = pst->uiIdxNext++;
		ks_fly_push(pst, uiIdx, fX);
		pst->fLatch = fX;
		pst->xLatchValid = 1;
		if (pst->uwHistCnt >= 2)
			pst->xStarted = 1;
		if (o_byJudge)
			*o_byJudge = KS_FLY_JUDGE_FIRST;
		return fX;
	}
	uiIdx = pst->uiIdxNext++;

	/* 1.趋势带参照,量出带外距离d(带内d=0) */
	ks_fly_band(pst, uiIdx, &fA, &fB);
	fD = 0.0f;
	if (fX < fA)
		fD = fA - fX;
	else if (fX > fB)
		fD = fX - fB;

	/* 2.振荡自愈:近64帧"判非好"占比>25%→进入振荡模式(门放宽);
	 * 已在振荡模式且占比<10%→退出。
	 * 存在意义:σ只由"过门的历史"估计,被拒帧进不了统计(选择偏差),门限偶然过紧时
	 * 会大量拒绝→σ只剩小残差→门更紧→死亡螺旋;振荡模式用含被拒帧的全幅偏差MAD把门
	 * 撑回信号摆动幅度,实现自愈|Yang.zj+用于新飞点检测 2026.10.24.174039 */
	fRatio = 0.0f;
	if (pst->uwJudgedCnt > 0)
	{
		for (i = 0, iSum = 0; i < pst->uwJudgedCnt; i++)
			iSum += pst->abyJudged[i];
		fRatio = (float)iSum / (float)pst->uwJudgedCnt;
	}
	if (pst->uwJudgedCnt >= KS_FLY_OSC_WIN)
	{
		if (pst->xOscOn == 0 && fRatio > KS_FLY_OSC_IN)
			pst->xOscOn = 1;
		else if (pst->xOscOn != 0 && fRatio < KS_FLY_OSC_OUT)
			pst->xOscOn = 0;
	}

	/* 3.确定σ与两道门槛:
	 * 主估计=差分MAD(需攒满8个差分);暖机σ=SIG_PROV×已有差分的中位绝对值
	 * (量纲自举,暖机门限≈9σ,宽松但不会螺旋);振荡模式生效时与全幅MAD取大
	 * |Yang.zj+用于新飞点检测 2026.10.24.174039 */
	if (pst->xSigmaValid)
	{
		fSigma = pst->fSigma;
	}
	else
	{
		m = pst->uwHistCnt - 1;
		fTmp = 0.0f;
		if (m > 0)
		{
			for (i = 0; i < m; i++)
				s_afDiff[i] = fabsf(pst->afHistVal[i + 1] - pst->afHistVal[i]);
			fTmp = ks_fly_median(s_afDiff, m);
		}
		fSigma = KS_FLY_SIG_PROV * ((fTmp > KS_FLY_EPS) ? fTmp : KS_FLY_EPS);
	}
	if (pst->xOscOn != 0 && pst->uwAllDevCnt >= 8)
	{
		for (i = 0; i < pst->uwAllDevCnt; i++)
			s_afDev[i] = pst->afAllDev[i];
		fTmp = KS_FLY_MAD_C * ks_fly_median(s_afDev, pst->uwAllDevCnt);
		if (fTmp > fSigma)
			fSigma = fTmp;
	}
	fTOut = KS_FLY_K * fSigma;			/* 外门槛T_out=K×σ:超过才算强异常 */
	fTRet = KS_FLY_RET_FRAC * KS_FLY_K * fSigma;	/* 回归门槛T_ret=0.5K×σ:候选期内小于它确认回到原趋势 */

	/* 4.判定状态机(按优先级)|Yang.zj+用于新飞点检测 2026.10.24.174039 */
	if (pst->iQuar > 0)
	{
		/* (a)观察期(刚确认过阶跃):过门→值进历史(参照跟上新电平)但输出/锁存仍是
		 * 旧电平(防等值飞点串污染输出);未过门→撤销观察记1次强超门 */
		if (fD <= fTOut)
		{
			pst->iQuar--;
			ks_fly_push(pst, uiIdx, fX);
			fOut = pst->fLatch;
			byJudge = KS_FLY_JUDGE_QUAR;
		}
		else
		{
			pst->iQuar = 0;
			pst->iConsec = 1;
			fOut = pst->fLatch;
			byJudge = KS_FLY_JUDGE_FAKE;
		}
	}
	else if (pst->iConsec > 0)
	{
		/* (b)候选期(已出现强异常):迟滞判回归/续强/暂缓 */
		if (fD <= fTRet)
		{
			fOut = ks_fly_good(pst, uiIdx, fX);	/* 明确回到原趋势:此前的强超门判定为飞点,本帧按好点 */
		}
		else if (fD > fTOut)
		{
			pst->iHold = 0;
			pst->iConsec++;
			if (pst->iConsec >= KS_FLY_STEP_CONFIRM)
			{
				/* 连续强超门满确认帧数→确认阶跃:历史重建为新电平单点,
				 * 锁存不动(输出仍旧电平),σ沿用(阶跃只换电平不换噪声) */
				pst->afHistVal[0] = fX;
				pst->auiHistIdx[0] = uiIdx;
				pst->uwHistCnt = 1;
				pst->iConsec = 0;
				pst->iQuar = KS_FLY_QUAR_N;
				fOut = pst->fLatch;
				byJudge = KS_FLY_JUDGE_STEP;
			}
			else
			{
				fOut = pst->fLatch;
				byJudge = KS_FLY_JUDGE_FAKE;
			}
		}
		else
		{
			/* 迟滞带内:暂缓≠判死,不进历史;连续暂缓满KS_FLY_HOLD_MAX帧按正常值吸收 */
			pst->iHold++;
			if (pst->iHold >= KS_FLY_HOLD_MAX)
				fOut = ks_fly_good(pst, uiIdx, fX);
			else
			{
				fOut = pst->fLatch;
				byJudge = KS_FLY_JUDGE_HOLD;
			}
		}
	}
	else if (fD <= fTOut)
	{
		/* (c)正常态:带内即好,原值输出 */
		fOut = ks_fly_good(pst, uiIdx, fX);
	}
	else
	{
		/* 记1次强超门(下一帧来对质),本帧输出锁存 */
		pst->iConsec = 1;
		fOut = pst->fLatch;
		byJudge = KS_FLY_JUDGE_FAKE;
	}

	/* 5.帧末记账(供步骤2的振荡检测)|Yang.zj+用于新飞点检测 2026.10.24.174039 */
	ks_fly_note_judged(pst, (byJudge != KS_FLY_JUDGE_GOOD && byJudge != KS_FLY_JUDGE_QUAR) ? 1 : 0);
	ks_fly_note_alldev(pst, fabsf(fX - (fA + fB) * 0.5f));

	if (o_byJudge)
		*o_byJudge = byJudge;
	return fOut;
}

/* 复位:清零全部状态(工况切换/信号源切换时调用,新工况的历史不可信)
 * |Yang.zj+用于新飞点检测 2026.10.24.174039 */
static void ks_fly_reset(KsFlyRemover *pst)
{
	memset(pst, 0, sizeof(KsFlyRemover));
}

/* ---------------- 对外接口:纵向/横向两个独立实例 ---------------- */

void KS_FlyRemove_Reset_V(void)
{
	ks_fly_reset(&s_stFlyV);
}

void KS_FlyRemove_Reset_H(void)
{
	ks_fly_reset(&s_stFlyH);
}

float KS_FlyRemove_Feed_V(float i_fErr, uint8_t *o_byJudge)
{
	return ks_fly_feed(&s_stFlyV, i_fErr, o_byJudge);
}

float KS_FlyRemove_Feed_H(float i_fErr, uint8_t *o_byJudge)
{
	return ks_fly_feed(&s_stFlyH, i_fErr, o_byJudge);
}
