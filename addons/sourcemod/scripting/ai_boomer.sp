#pragma semicolon 1
#pragma newdecls required

// 头文件
#include <sourcemod>
#include <sdktools>
#include <left4dhooks>
#include "treeutil\treeutil.sp"

#define CVAR_FLAG FCVAR_NOTIFY
#define EYE_ANGLE_UP_HEIGHT 15.0
#define NAV_MESH_HEIGHT 20.0
#define FALL_DETECT_HEIGHT 120.0
#define COMMAND_INTERVAL 1.0
#define PLAYER_HEIGHT 72.0
// 性能：GetClientAimTarget / GetClosetSurvivorDistance 的刷新间隔（tick）
#define BOOMER_SCAN_INTERVAL 3

// Velocity
enum VelocityOverride {
	VelocityOvr_None = 0,
	VelocityOvr_Velocity,
	VelocityOvr_OnlyWhenNegative,
	VelocityOvr_InvertReuseVelocity
};

enum AimType
{
	AimEye,
	AimBody,
	AimChest
};

public Plugin myinfo = 
{
	name 			= "Ai Boomer 2.0",
	author 			= "夜羽真白",
	description 	= "Ai Boomer 增强 2.0 版本",
	version 		= "2.0.0.0",
	url 			= "https://steamcommunity.com/id/saku_ra/"
}

ConVar g_hAllowBhop, g_hBhopSpeed, g_hUpVision, g_hUpVisionAngle, g_hTurnVision, g_hForceBile, g_hForceBileAngle, g_hBileFindRange, g_hVomitRange, g_hVomitMaxDamageDist, g_hVomitDuration, g_hVomitInterval, g_hTurnInterval;
// Bools
bool can_bile[MAXPLAYERS + 1] = { true }, in_bile_interval[MAXPLAYERS + 1] = { false };
// 上一帧是否在喷吐，用于检测“喷吐开始”
bool g_bSpraying[MAXPLAYERS + 1] = { false };
// 旋转视角：目标快照的轮转索引、当前盯着的生还者、当前目标已停留的帧数
int g_iTurnIndex[MAXPLAYERS + 1];
int g_iTurnTarget[MAXPLAYERS + 1];
int g_iTurnFrame[MAXPLAYERS + 1];
// 当前目标是不是“兜底”的最近生还者（兜底目标即使带胆汁也不再反复重选）
bool g_bTurnFallback[MAXPLAYERS + 1];
// Lists
ArrayList targetList[MAXPLAYERS + 1] = { null };
// 性能：昂贵查询的结果缓存（瞄准目标、最近生还者距离）
int g_iScanTick[MAXPLAYERS + 1];
int g_iCachedTarget[MAXPLAYERS + 1];
int g_iCachedNearestDist[MAXPLAYERS + 1];

public void OnPluginStart()
{
	// CreateConVars
	g_hAllowBhop = CreateConVar("ai_BoomerBhop", "1", "是否开启 Boomer 连跳", CVAR_FLAG, true, 0.0, true, 1.0);
	g_hBhopSpeed = CreateConVar("ai_BoomerBhopSpeed", "120.0", "Boomer 连跳速度", CVAR_FLAG, true, 0.0);
	g_hUpVision = CreateConVar("ai_BoomerUpVision", "1", "Boomer 喷吐时是否上抬视角", CVAR_FLAG, true, 0.0, true, 1.0);
	g_hUpVisionAngle = CreateConVar("ai_BoomerUpVisionAngle", "25.0", "Boomer 喷吐时的最大上抬角度，按距离从 0 线性增加到此值（0 = 不抬）", CVAR_FLAG, true, 0.0, true, 60.0);
	g_hTurnVision = CreateConVar("ai_BoomerTurnVision", "1", "Boomer 喷吐时是否旋转视角", CVAR_FLAG, true, 0.0, true, 1.0);
	g_hForceBile = CreateConVar("ai_BoomerForceBile", "1", "是否开启生还者到 Boomer 喷吐范围内强制被喷", CVAR_FLAG, true, 0.0, true, 1.0);
	g_hForceBileAngle = CreateConVar("ai_BoomerForceBileAngle", "30.0", "强制被喷的正面夹角（度），只有在这个夹角内的生还者才会被强制喷到，0 或 180 = 不限方向", CVAR_FLAG, true, 0.0, true, 180.0);
	g_hBileFindRange = CreateConVar("ai_BoomerBileFindRange", "300", "在这个距离内有被控或倒地的生还 Boomer 会优先攻击，0 = 关闭此功能", CVAR_FLAG, true, 0.0);
	g_hTurnInterval = CreateConVar("ai_BoomerTurnInterval", "20", "Boomer 喷吐旋转视角时每隔多少帧转移一个目标", CVAR_FLAG, true, 0.0);
	g_hVomitRange = FindConVar("z_vomit_range");
	g_hVomitMaxDamageDist = FindConVar("z_vomit_maxdamagedist");
	g_hVomitDuration = FindConVar("z_vomit_duration");
	g_hVomitInterval = FindConVar("z_vomit_interval");
	// HookEvents
	HookEvent("player_spawn", evt_PlayerSpawn);
	HookEvent("player_shoved", evt_PlayerShoved);
	// 【修复】预建目标集合句柄：
	// AI Boomer 有可能在插件加载前就已经存在（例如人类玩家断开后由 Bot 接管，不会再触发 player_spawn），
	// 这时 targetList[client] 一直是 null，OnPlayerRunCmd 里调用 ArrayList.Length 就会抛 Invalid Handle 0。
	for (int i = 0; i <= MAXPLAYERS; i++)
	{
		if (targetList[i] == null) { targetList[i] = new ArrayList(2); }
	}
	// SetConVars
	//SetConVarFloat(FindConVar("boomer_exposed_time_tolerance"), 10000.0);
	//SetConVarFloat(FindConVar("boomer_vomit_delay"), 0.1);
}
public void OnPluginEnd()
{
	//ResetConVar(FindConVar("boomer_exposed_time_tolerance"));
	//ResetConVar(FindConVar("boomer_vomit_delay"));
	for (int i = 0; i < MAXPLAYERS + 1; i++) { delete targetList[i]; }
}

public void evt_PlayerShoved(Event event, const char[] name, bool dontBroadcast)
{
	int client = GetClientOfUserId(event.GetInt("userid"));
	if (IsBoomer(client))
	{
		in_bile_interval[client] = true;
		// 定时器只记录 serial，避免玩家断线后索引被复用而作用到新玩家
		CreateTimer(1.5, Timer_ResetAbility, GetClientSerial(client));
	}
}
public void evt_PlayerSpawn(Event event, const char[] name, bool dontBroadcast)
{
	int client = GetClientOfUserId(event.GetInt("userid"));
	if (IsBoomer(client))
	{
		can_bile[client] = true;
		in_bile_interval[client] = false;
		g_bSpraying[client] = false;
		g_iTurnIndex[client] = -1;
		g_iTurnTarget[client] = 0;
		g_iTurnFrame[client] = 0;
		g_bTurnFallback[client] = false;
		// 性能：重置缓存，避免沿用上一世的数据
		g_iScanTick[client] = 0;
		g_iCachedTarget[client] = 0;
		g_iCachedNearestDist[client] = -1;
		// Build ArrayList
		if (targetList[client] != null) { targetList[client].Clear(); }
		else { targetList[client] = new ArrayList(2); }
	}
}

public Action OnPlayerRunCmd(int client, int &buttons, int &impulse, float vel[3], float angles[3])
{
	if (IsBoomer(client) && IsPlayerAlive(client))
	{
		float self_eye_pos[3] = {0.0}, target_eye_pos[3] = {0.0}, vec_speed[3] = {0.0}, cur_speed = 0.0, fclientEyeAngles[3] = {0.0};
		// 性能：GetClientAimTarget 是射线、GetClosetSurvivorDistance 要扫全部客户端，
		// 原先每 tick 都做；改为每 BOOMER_SCAN_INTERVAL tick 刷新一次并缓存
		if (g_iScanTick[client] >= BOOMER_SCAN_INTERVAL)
		{
			g_iScanTick[client] = 0;
			g_iCachedTarget[client] = GetClientAimTarget(client, true);
			g_iCachedNearestDist[client] = GetClosetSurvivorDistance(client);
		}
		else
		{
			g_iScanTick[client]++;
		}
		// 【修复】isAbilityUsing 在 ability 无效时不会被赋值，必须显式初始化，否则是随机值
		int flags = GetEntityFlags(client), target = g_iCachedTarget[client], closet_survivor_dist = g_iCachedNearestDist[client], ability = -1, isAbilityUsing = 0;
		bool has_sight = view_as<bool>(GetEntProp(client, Prop_Send, "m_hasVisibleThreats"));
		GetEntPropVector(client, Prop_Data, "m_vecVelocity", vec_speed);
		cur_speed = SquareRoot(Pow(vec_speed[0], 2.0) + Pow(vec_speed[1], 2.0));
		ability = GetEntPropEnt(client, Prop_Send, "m_customAbility");
		if (IsValidEntity(ability))
		{
			isAbilityUsing = GetEntProp(ability, Prop_Send, "m_isSpraying");
		}
		GetClientEyePosition(client, self_eye_pos);
		GetClientEyeAngles(client, fclientEyeAngles);
		// 检测“喷吐开始”的那一帧：记录一次 z_vomit_maxdamagedist 内、有视线的生还者快照
		bool spraying = (isAbilityUsing != 0);
		if (spraying && !g_bSpraying[client])
		{
			BuildTurnTargets(client);
		}
		g_bSpraying[client] = spraying;
		if (/*has_sight && */IsValidSurvivor(target) && /*!in_bile_interval[client] && targetList[client].Length < 1*/ isAbilityUsing)
		{
			float aim_angles[3] = {0.0};
			ComputeAimAngles(client, target, aim_angles, AimEye);
			GetClientEyePosition(target, target_eye_pos);
			// 喷吐过程中继续按当前目标距离抬角
			ApplyVomitLift(aim_angles, GetVectorDistance(self_eye_pos, target_eye_pos));
			TeleportEntity(client, NULL_VECTOR, aim_angles, NULL_VECTOR);
		}
		// 旋转视角：喷吐过程中轮流看向“z_vomit_maxdamagedist 内、还没被喷到”的生还者；
		// 范围内的人都被喷过了（或范围内没人）就改为盯着最近的生还者。
		if (g_hTurnVision.BoolValue && isAbilityUsing)
		{
			int turnInterval = g_hTurnInterval.IntValue;
			if (turnInterval < 1) { turnInterval = 1; }

			g_iTurnFrame[client] += 1;
			int turnTarget = g_iTurnTarget[client];
			// 停留时间到了、目标失效或已经被喷到，就换下一个
			if (g_iTurnFrame[client] >= turnInterval
				|| !IsValidSurvivor(turnTarget) || !IsPlayerAlive(turnTarget)
				|| (!g_bTurnFallback[client] && IsClientBiled(turnTarget)))
			{
				turnTarget = PickTurnTarget(client);
				g_iTurnTarget[client] = turnTarget;
				g_iTurnFrame[client] = 0;
			}

			if (IsValidSurvivor(turnTarget) && IsPlayerAlive(turnTarget))
			{
				float aimAngles[3] = {0.0};
				ComputeAimAngles(client, turnTarget, aimAngles, AimEye);
				GetClientEyePosition(turnTarget, target_eye_pos);
				// 按到该目标的距离抬角：贴脸不抬，接近喷吐射程时抬到最大值
				ApplyVomitLift(aimAngles, GetVectorDistance(self_eye_pos, target_eye_pos));
				TeleportEntity(client, NULL_VECTOR, aimAngles, NULL_VECTOR);
			}
		}
		// 靠近生还者，立即喷吐
		// Player_IsVisible_To 的第一个参数才是观察者，原来写成 (target, client) 判断方向反了
		if ((flags & FL_ONGROUND) && IsValidSurvivor(target) && has_sight && closet_survivor_dist <= RoundToNearest(1.0 * g_hVomitRange.FloatValue) && !in_bile_interval[client] && can_bile[client] && Player_IsVisible_To(client, target))
		{
			// 开火前先把视角对准并按距离抬起：之前只在 m_isSpraying 为真后才抬，第一发呕吐物吃不到
			if (g_hUpVision.BoolValue)
			{
				float aim_angles[3] = {0.0};
				ComputeAimAngles(client, target, aim_angles, AimEye);
				GetClientEyePosition(target, target_eye_pos);
				ApplyVomitLift(aim_angles, GetVectorDistance(self_eye_pos, target_eye_pos));
				TeleportEntity(client, NULL_VECTOR, aim_angles, NULL_VECTOR);
			}
			buttons |= IN_FORWARD;
			buttons |= IN_ATTACK;
			// 冷却计时从喷吐开始算起，用 serial 防止玩家断线后索引被复用
			CreateTimer(g_hVomitDuration.FloatValue, Timer_ResetBile, GetClientSerial(client));
			can_bile[client] = false;
		}
		// 目标是被控或者倒地的生还，则令其蹲下攻击
		//if (IsValidSurvivor(target) && (IsClientIncapped(target) || IsClientPinned(target)))
		//{
		//	buttons |= IN_DUCK;
		//	buttons |= IN_ATTACK2;
		//}
		// 强行被喷
		// 【修复】原来同时要求 (buttons & IN_ATTACK) 和 isAbilityUsing，实际几乎不可能同时成立：
		//   - 插件只在“决定喷吐”的那一帧给 buttons 置 IN_ATTACK，而这一帧 m_isSpraying 还是 0；
		//   - 下一帧开始喷吐时 m_isSpraying 变 1，但按钮已经交还给 Bot AI，多数情况下它不会按住攻击键。
		// 所以这里只保留 isAbilityUsing（确实在喷吐）。
		if (g_hForceBile.BoolValue && (flags & FL_ONGROUND) && !in_bile_interval[client] && isAbilityUsing && IsValidSurvivor(target))
		{
			in_bile_interval[client] = true;
			for (int i = 1; i <= MaxClients; i++)
			{
				if (IsClientConnected(i) && IsClientInGame(i) && GetClientTeam(i) == view_as<int>(TEAM_SURVIVOR) && IsPlayerAlive(i))
				{
					GetClientEyePosition(i, target_eye_pos);
					// 只强制喷正面前方的生还者，避免把站在胖子背后的人也一起喷了
					if (!IsInFrontOfBoomer(fclientEyeAngles, self_eye_pos, target_eye_pos, g_hForceBileAngle.FloatValue)) { continue; }
					Handle hTrace = TR_TraceRayFilterEx(self_eye_pos, target_eye_pos, MASK_VISIBLE, RayType_EndPoint, TR_RayFilter, client);
					if (!TR_DidHit(hTrace) || TR_GetEntityIndex(hTrace) == i)
					{
						if (GetVectorDistance(self_eye_pos, target_eye_pos) <= g_hVomitMaxDamageDist.FloatValue)
						{
							L4D_CTerrorPlayer_OnVomitedUpon(i, client);
						}
					}
					delete hTrace;
				}
			}
			CreateTimer(g_hVomitInterval.FloatValue, Timer_ResetAbility, GetClientSerial(client));
		}
		// 连跳
		if (g_hAllowBhop.BoolValue /*&& has_sight*/ && (flags & FL_ONGROUND) /*&& 0.5 * g_hVomitRange.FloatValue < closet_survivor_dist < 10000.0*/ && cur_speed > 180.0/* && IsValidSurvivor(target)*/)
		{
			buttons |= IN_DUCK;
			buttons |= IN_JUMP;
			if(buttons & IN_FORWARD)
			{
				//Client_Push(client, fclientEyeAngles, g_hBhopSpeed.FloatValue, VelocityOverride:{VelocityOvr_None,VelocityOvr_None,VelocityOvr_None});
				Client_Push(client, fclientEyeAngles, g_hBhopSpeed.FloatValue, view_as<VelocityOverride>({VelocityOvr_None, VelocityOvr_None, VelocityOvr_None}));
			}
			else if(buttons & IN_BACK)
			{
				fclientEyeAngles[1] += 180.0;
				//Client_Push(client, fclientEyeAngles, g_hBhopSpeed.FloatValue*2, VelocityOverride:{VelocityOvr_None,VelocityOvr_None,VelocityOvr_None});
				Client_Push(client, fclientEyeAngles, g_hBhopSpeed.FloatValue*2, view_as<VelocityOverride>({VelocityOvr_None, VelocityOvr_None, VelocityOvr_None}));
			}
			else if(buttons & IN_MOVELEFT)
			{
				fclientEyeAngles[1] += 45.0;
				//Client_Push(client, fclientEyeAngles, g_hBhopSpeed.FloatValue, VelocityOverride:{VelocityOvr_None,VelocityOvr_None,VelocityOvr_None});
				Client_Push(client, fclientEyeAngles, g_hBhopSpeed.FloatValue, view_as<VelocityOverride>({VelocityOvr_None, VelocityOvr_None, VelocityOvr_None}));
			}
			else if(buttons & IN_MOVERIGHT)
			{
				fclientEyeAngles[1] += -45.0;
				//Client_Push(client, fclientEyeAngles, g_hBhopSpeed.FloatValue, VelocityOverride:{VelocityOvr_None,VelocityOvr_None,VelocityOvr_None});
				Client_Push(client, fclientEyeAngles, g_hBhopSpeed.FloatValue, view_as<VelocityOverride>({VelocityOvr_None, VelocityOvr_None, VelocityOvr_None}));
			}
			else
			{
				//Client_Push(client, fclientEyeAngles, g_hBhopSpeed.FloatValue, VelocityOverride:{VelocityOvr_None,VelocityOvr_None,VelocityOvr_None});
				Client_Push(client, fclientEyeAngles, g_hBhopSpeed.FloatValue, view_as<VelocityOverride>({VelocityOvr_None, VelocityOvr_None, VelocityOvr_None}));
			}
			//return Plugin_Continue;
		}
		// 爬梯时，禁止连跳
		if (GetEntityMoveType(client) & MOVETYPE_LADDER)
		{
			buttons &= ~IN_JUMP;
			buttons &= ~IN_DUCK;
		}
	}
	return Plugin_Continue;
}
// 重置胖子能力使用限制
public Action Timer_ResetAbility(Handle timer, any serial)
{
	int client = GetClientFromSerial(serial);
	if (client != 0 && IsBoomer(client) && IsPlayerAlive(client))
	{
		can_bile[client] = true;
		in_bile_interval[client] = false;
		return Plugin_Continue;
	}
	return Plugin_Stop;
}
public Action Timer_ResetBile(Handle timer, any serial)
{
	int client = GetClientFromSerial(serial);
	if (client != 0 && IsBoomer(client) && IsPlayerAlive(client))
	{
		can_bile[client] = false;
		in_bile_interval[client] = true;
		// 喷吐时间过后，清除目标快照与转视角状态
		if (targetList[client] != null) { targetList[client].Clear(); }
		g_iTurnIndex[client] = -1;
		g_iTurnTarget[client] = 0;
		g_iTurnFrame[client] = 0;
		g_bTurnFallback[client] = false;
		// 总冷却按 z_vomit_interval 计算：本计时器是在喷吐开始时就创建的，此时已经过去 z_vomit_duration
		float remain = g_hVomitInterval.FloatValue - g_hVomitDuration.FloatValue;
		if (remain < 0.0) { remain = 0.0; }
		CreateTimer(remain, Timer_ResetAbility, GetClientSerial(client));
		return Plugin_Continue;
	}
	return Plugin_Stop;
}

// 获取目标
public Action L4D2_OnChooseVictim(int specialInfected, int &curTarget)
{
	if (IsBoomer(specialInfected) && IsPlayerAlive(specialInfected))
	{
		float eyePos[3] = {0.0}, targetEyePos[3] = {0.0}, dist = 0.0;
		GetClientEyePosition(specialInfected, eyePos);
		// 寻找范围内符合要求的玩家，优先找被控或者倒地的
		for (int i = 1; i <= MaxClients; i++)
		{
			if (IsClientInGame(i) && GetClientTeam(i) == TEAM_SURVIVOR && IsPlayerAlive(i) && (IsClientIncapped(i) || IsClientPinned(i)))
			{
				GetClientEyePosition(i, targetEyePos);
				// 修复：原先把两点的 Z 都置 0，射线贴地/钻入地面，几乎必然命中 worldspawn，
				// 导致“优先攻击被控/倒地生还者”永远选不中，这里使用真实的眼睛高度。
				dist = GetVectorDistance(eyePos, targetEyePos);
				if (g_hBileFindRange.FloatValue > 0.0 && dist <= g_hBileFindRange.FloatValue)
				{
					Handle hTrace = TR_TraceRayFilterEx(eyePos, targetEyePos, MASK_VISIBLE, RayType_EndPoint, TR_RayFilter, specialInfected);
					bool visible = (!TR_DidHit(hTrace) || TR_GetEntityIndex(hTrace) == i);
					// 修复：原来 return 在 delete 之前，选中目标时会泄漏 trace 句柄
					delete hTrace;
					if (visible)
					{
						curTarget = i;
						return Plugin_Changed;
					}
				}
			}
		}
	}
	return Plugin_Continue;
}



// 方法，是否 AI 胖子
bool IsBoomer(int client)
{
	return view_as<bool>(GetInfectedClass(client) == view_as<int>(ZC_BOOMER) && IsFakeClient(client));
}

// 胖子连跳
stock void Client_Push(int client, float clientEyeAngle[3], float power,VelocityOverride override[3] = {VelocityOvr_None, VelocityOvr_None, VelocityOvr_None}) 
{
	float forwardVector[3];
	float newVel[3];
	
	GetAngleVectors(clientEyeAngle, forwardVector, NULL_VECTOR, NULL_VECTOR);
	NormalizeVector(forwardVector, forwardVector);
	ScaleVector(forwardVector, power);
	//PrintToChatAll("Tank velocity: %.2f", forwardVector[1]);
	
	GetEntPropVector(client, Prop_Data, "m_vecAbsVelocity", newVel);
	
	for( int i = 0; i < 3; i++ ) 
	{
		switch( override[i] ) 
		{
			case VelocityOvr_Velocity: 
			{
				newVel[i] = 0.0;
			}
			case VelocityOvr_OnlyWhenNegative: 
			{				
				if( newVel[i] < 0.0 ) 
				{
					newVel[i] = 0.0;
				}
			}
			case VelocityOvr_InvertReuseVelocity: 
			{				
				if( newVel[i] < 0.0 ) 
				{
					newVel[i] *= -1.0;
				}
			}
		}
		
		newVel[i] += forwardVector[i];
	}
	
	SetEntPropVector(client, Prop_Data, "m_vecAbsVelocity", newVel);
}

void ComputeAimAngles(int client, int target, float angles[3], AimType type = AimEye)
{
	float selfpos[3], targetpos[3], lookat[3];
	GetClientEyePosition(client, selfpos);
	switch (type)
	{
		case AimEye:
		{
			GetClientEyePosition(target, targetpos);
		}
		case AimBody:
		{
			GetClientAbsOrigin(target, targetpos);
		}
		case AimChest:
		{
			GetClientAbsOrigin(target, targetpos);
			targetpos[2] += 45.0;
		}
	}
	MakeVectorFromPoints(selfpos, targetpos, lookat);
	GetVectorAngles(lookat, angles);
}

// 按距离缩放喷吐仰角：近距离不抬，接近 z_vomit_range 时抬到 ai_BoomerUpVisionAngle
// Source 里 pitch 为负代表向上，所以这里是对 pitch 做减法
void ApplyVomitLift(float angles[3], float distance)
{
	if (!g_hUpVision.BoolValue) { return; }

	float maxLift = g_hUpVisionAngle.FloatValue;
	if (maxLift <= 0.0) { return; }

	float nearRange = 100.0;
	float farRange = g_hVomitRange.FloatValue;
	// 呕吐物的实际有效距离是 z_vomit_maxdamagedist，取较小值做参考，避免服务器把 z_vomit_range 调大后抬角曲线被拉平
	float maxDamageDist = g_hVomitMaxDamageDist.FloatValue;
	if (maxDamageDist > 0.0 && maxDamageDist < farRange) { farRange = maxDamageDist; }
	if (farRange <= nearRange) { farRange = nearRange + 1.0; }

	float lift = 0.0;
	if (distance > nearRange)
	{
		lift = (distance - nearRange) / (farRange - nearRange) * maxLift;
	}

	if (lift < 0.0) { lift = 0.0; }
	else if (lift > maxLift) { lift = maxLift; }

	angles[0] -= lift;
}

// 喷吐开始时记录一次 z_vomit_maxdamagedist 内、有视线的生还者（按距离从近到远），供转视角轮换
void BuildTurnTargets(int client)
{
	g_iTurnIndex[client] = -1;
	g_iTurnTarget[client] = 0;
	g_iTurnFrame[client] = 0;
	g_bTurnFallback[client] = false;

	ArrayList list = targetList[client];
	if (list == null) { return; }
	list.Clear();

	float selfEye[3] = {0.0}, targetEye[3] = {0.0};
	GetClientEyePosition(client, selfEye);
	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsClientInGame(i) || GetClientTeam(i) != view_as<int>(TEAM_SURVIVOR) || !IsPlayerAlive(i)) { continue; }

		GetClientEyePosition(i, targetEye);
		float dist = GetVectorDistance(selfEye, targetEye);
		if (dist > g_hVomitMaxDamageDist.FloatValue) { continue; }

		Handle trace = TR_TraceRayFilterEx(selfEye, targetEye, MASK_VISIBLE, RayType_EndPoint, TR_RayFilter, client);
		bool visible = (!TR_DidHit(trace) || TR_GetEntityIndex(trace) == i);
		delete trace;
		if (!visible) { continue; }

		list.Set(list.Push(dist), i, 1);
	}

	if (list.Length > 1) { list.Sort(Sort_Ascending, Sort_Float); }
}

// 从快照里挑下一个“活着、还没被喷到”的生还者；都被喷过了（或快照为空）则返回最近的生还者
int PickTurnTarget(int client)
{
	ArrayList list = targetList[client];
	if (list != null && list.Length > 0)
	{
		int n = list.Length;
		for (int k = 0; k < n; k++)
		{
			g_iTurnIndex[client] = (g_iTurnIndex[client] + 1) % n;
			int cand = list.Get(g_iTurnIndex[client], 1);
			if (IsValidSurvivor(cand) && IsPlayerAlive(cand) && !IsClientBiled(cand))
			{
				g_bTurnFallback[client] = false;
				return cand;
			}
		}
	}

	g_bTurnFallback[client] = true;
	return GetClosetSurvivor(client);
}

// 判断生还者是否处于胆汁状态：m_vomitStart 为绝对时间，胆汁持续约 20 秒
bool IsClientBiled(int client)
{
	if (!IsValidSurvivor(client) || !IsPlayerAlive(client)) { return false; }
	float vomitStart = GetEntPropFloat(client, Prop_Send, "m_vomitStart");
	return vomitStart > 0.0 && (vomitStart + 20.0) > GetGameTime();
}

// 判断目标是否在胖子正面夹角内：只比较水平方向，忽略俯仰；maxAngle <= 0 或 >= 180 表示不限方向
bool IsInFrontOfBoomer(const float eyeAngles[3], const float selfEyePos[3], const float targetEyePos[3], float maxAngle)
{
	if (maxAngle <= 0.0 || maxAngle >= 180.0) { return true; }

	float boomerForward[3];
	GetAngleVectors(eyeAngles, boomerForward, NULL_VECTOR, NULL_VECTOR);
	boomerForward[2] = 0.0;
	if (GetVectorLength(boomerForward) < 0.001) { return true; }
	NormalizeVector(boomerForward, boomerForward);

	float toTarget[3];
	MakeVectorFromPoints(selfEyePos, targetEyePos, toTarget);
	toTarget[2] = 0.0;
	if (GetVectorLength(toTarget) < 1.0) { return true; }
	NormalizeVector(toTarget, toTarget);

	float dot = GetVectorDotProduct(boomerForward, toTarget);
	if (dot > 1.0) { dot = 1.0; }
	else if (dot < -1.0) { dot = -1.0; }
	return RadToDeg(ArcCosine(dot)) <= maxAngle;
}

/* void GetBileTarget(int client, float selfPos[3], float eyePos[3])
{
	int index = 0;
	float[3] targetPos[3] = {0.0}, targetEyePos[3] = {0.0};
	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i) && GetClientTeam(i) == TEAM_SURVIVOR && IsPlayerAlive(i))
		{
			GetClientAbsOrigin(i, targetPos);
			GetClientEyePosition(i, targetEyePos);
			if (GetVectorDistance(selfPos, targetPos) <= g_hVomitMaxDamageDist.FloatValue)
			{
				Handle hTrace = TR_TraceRayFilterEx(eyePos, targetEyePos, MASK_VISIBLE, RayType_EndPoint, TR_RayFilter, client);
				if (!TR_DidHit(hTrace) || TR_GetEntityIndex(hTrace) == i) { bile_target[client][index++] = i; }
				delete hTrace;
			}
		}
	}
	bile_target_num[client][0] = index;
} */
// old version
/* if (bile_target_num[client][0] >= 1 && g_hTurnVision.BoolValue && !in_bile_interval[client])
{
	// LogMessage("[Ai-Boomer]：当前Boomer的bile_target_num[0]：%d，[1]：%d，[2]：%d", bile_target_num[client][0], bile_target_num[client][1], bile_target_num[client][2]);
	if (IsValidSurvivor(bile_target[client][bile_target_num[client][1]]) && bile_target_num[client][2] < g_hTurnInterval.IntValue)
	{
		float aim_angles[3] = {0.0}, dist = 0.0, height = 0.0;
		dist = GetVectorDistance(self_pos, target_pos);
		height = self_pos[2] - target_pos[2];
		ComputeAimAngles(client, bile_target[client][bile_target_num[client][1]], aim_angles, AimEye);
		if (g_hUpVision.BoolValue)
		{
			if (height == 0.0 || height < 0.0)
			{
				aim_angles[0] -= dist / (PLAYER_HEIGHT * 4.3);
			}
			else if (height > 0.0)
			{
				aim_angles[0] -= dist / (PLAYER_HEIGHT * 5);
			}
		}
		TeleportEntity(client, NULL_VECTOR, aim_angles, NULL_VECTOR);
		bile_target_num[client][2] += 1;
	}
	// 当前目标索引小于目标数目时，目标索引 + 1，重置循环次数
	else if (bile_target_num[client][1] < bile_target_num[client][0])
	{
		bile_target_num[client][1] += 1;
		bile_target_num[client][2] = 0;
	}
	// 最后一个目标循环完成，表示喷完了，此时重置 Boomer 目标数组
	else if (bile_target_num[client][1] == bile_target_num[client][0])
	{
		ResetBileTarget(client);
	}
} */
// 当前 Boomer 目标数组中没有目标时，开始计算范围内是否有目标
/* if (IsBoomer(attacker) && IsValidSurvivor(victim) && bile_target_num[attacker][0] < 1)
{
	// 计算范围内的玩家
	int target_num = 0;
	float self_pos[3] = {0.0}, target_pos[3] = {0.0}, self_eye_pos[3] = {0.0}, target_eye_pos[3] = {0.0};
	GetClientAbsOrigin(attacker, self_pos);
	GetClientEyePosition(attacker, self_eye_pos);
	for (int i = 1; i <= MaxClients; i++)
	{
		if (i != victim && IsClientConnected(i) && IsClientInGame(i) && GetClientTeam(i) == view_as<int>(TEAM_SURVIVOR) && IsPlayerAlive(i))
		{
			GetClientAbsOrigin(i, target_pos);
			GetClientEyePosition(i, target_eye_pos);
			if (GetVectorDistance(self_pos, target_pos) <= g_hVomitMaxDamageDist.FloatValue)
			{
				// 判断可视性
				Handle hTrace = TR_TraceRayFilterEx(self_eye_pos, target_eye_pos, MASK_VISIBLE, RayType_EndPoint, TR_RayFilter, attacker);
				if (!TR_DidHit(hTrace) || TR_GetEntityIndex(hTrace) == i)
				{
					bile_target[attacker][target_num++] = i;
					// PrintToConsoleAll("[Ai-Boomer]：在范围内的玩家 %N，实际i的值 %N，加入玩家", bile_target[attacker][target_num], i);
				}
				delete hTrace;
			}
		}
	}
	// LogMessage("[Ai-Boomer]：当前范围内的目标：%d 个", target_num);
	bile_target_num[attacker][0] = target_num;
} */
/* void ResetBileTarget(int client)
{
	for (int i = 1; i <= MaxClients; i++)
	{
		bile_target[client][i] = 0;
	}
	bile_target_num[client][0] = bile_target_num[client][1] = bile_target_num[client][2] = 0;
} */
// 阻止或恢复喷吐
/* void BlockBile(int client, bool block = true)
{
	int ability = GetEntPropEnt(client, Prop_Send,"m_customAbility");
	if (IsValidEntity(ability) && block)
	{
		SetEntPropFloat(ability, Prop_Send, "m_timestamp", GetGameTime() + 0.5);
	}
	else if (IsValidEntity(ability) && !block)
	{
		SetEntPropFloat(ability, Prop_Send, "m_timestamp", GetGameTime() - 0.5);
	}
} */