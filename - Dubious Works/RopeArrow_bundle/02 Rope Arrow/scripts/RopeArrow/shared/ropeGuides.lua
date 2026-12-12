---@omw-context none

-- Static-world policy for massless sliding guides. World queries are injected
-- and bounded here; material motion and tension belong to the Verlet solver.
local physics=require("scripts.RopeArrow.shared.ropePhysics")
local Guides={}
Guides.__index=Guides
-- The end release (PROPOSAL R7.4): the last guide goes once its material
-- coordinate is within this much of the rope's length.
local END_RELEASE_MATERIAL=0.5
function Guides.validMode(mode)
    return mode=="baseline" or mode=="awake" or mode=="collision_only"
end
-- F15 (R2.9, O1): awake is the mode that never sleeps.
function Guides.sleepAllowed(mode)
    return mode=="baseline" or mode=="collision_only"
end
-- options.witness(domain, from, to, radius) answers one support witness in
-- one domain ("physical" or "render"), as a query does; without it the
-- physical domain is query itself. options.rendering: the rope has rendering
-- rays, so a support may also be witnessed in the rendering domain.
function Guides.new(chain,query,mode,options)
    mode=mode or "baseline"
    assert(Guides.validMode(mode),"invalid_contact_mode")
    options=options or {}
    local witness=options.witness or function(domain,a,b,r)
        if domain~="physical" then return nil,"no_domain" end
        return query(a,b,r)
    end
    return setmetatable({chain=chain,query=query,witness=witness,rendering=options.rendering==true,
        entries={},pending={},cooldowns={},
        mode=mode,
        serial=0,cursor=1,diagnostics={},lastCandidate=nil,lastRejection=nil,lastRelease=nil,
        discoveryQueries=0,discoveryAttempted=false,
        sleeping=false,sleepEnabled=true,restReady=false,restQualifiedBy=nil,stillness=nil,auditState=nil,
        lastRouteRefusal=nil,lastSupportCount=nil},Guides)
end
function Guides:bump(key,amount)
    self.diagnostics[key]=(self.diagnostics[key] or 0)+(amount or 1)
end
function Guides:setMode(mode)
    if not Guides.validMode(mode) then return nil,"invalid_contact_mode" end
    if mode==self.mode then return true end
    if mode=="collision_only" then
        -- Remove spatial route constraints without moving particles, changing
        -- their velocities/rest lengths, or touching the arrow's fixed pin.
        for _,g in ipairs(self.chain:guides()) do
            local ok,err=self.chain:removeGuide(g.id)
            if not ok then return nil,err end
            self.entries[g.id]=nil
            self:bump("bendGuidesDisabled")
            self.lastRelease="contact_mode_disabled"
        end
        for id in pairs(self.entries) do self.entries[id]=nil end
    end
    self.pending={}; self.cooldowns={}
    self.discoveryQueries=0; self.discoveryAttempted=false; self.cursor=1
    self.lastCandidate=nil; self.lastRejection=nil
    self.mode=mode
    self:wake(Guides.sleepAllowed(mode) and "contact_mode_changed" or "rest_disabled")
    -- The rope's material is routed differently from here, so its history
    -- before the change says nothing about it after (R7.2).
    self:restartHistory()
    return true
end
-- The sleep switch (R2.9): off wakes the rope and keeps it awake.
function Guides:setSleepEnabled(enabled)
    self.sleepEnabled=enabled
    if not enabled then self:wake("sleep_disabled") end
end
function Guides:queue(index,from,to,contact)
    if self.mode=="collision_only" then return false end
    if self.pending[index] then return self.pending[index].feature~=nil end
    for _,g in ipairs(self.chain:guides()) do if g.linkIndex==index then return end end
    local c={linkIndex=index,particleIndex=index+1,startPosition=from,endPosition=to,
        hitPosition=contact.hitPosition,pinPosition=contact.point,
        normal=contact.normal,tangent=contact.tangent}
    self.pending[index]=c; self.lastCandidate=c; self:bump("bendCandidates")
    -- Preserve a verified wrap until it can be installed after the solver
    -- callback returns. Projecting its outgoing endpoint onto the roof first
    -- can throw the hanging material back onto the supported side.
    if not self.discoveryAttempted and index>=self.cursor
        and #self.chain:guides()<physics.MAX_BEND_PINS then
        self.discoveryAttempted=true; self.cursor=index%self.chain:segmentCount()+1
        c.feature,self.lastRejection=physics.findClearBend(c,from,to,function(a,b,r)
            self.discoveryQueries=self.discoveryQueries+1; self:bump("bendProbeQueries")
            return self.query(a,b,r)
        end)
        if not c.feature then self:bump("bendInsertionRejections") end
    end
    return c.feature~=nil
end
function Guides:update(now)
    -- Asleep the release checks pause; the audit checks the guides' faces
    -- (F15, R2.5).
    if self.mode=="collision_only" or self.sleeping then return end
    local remaining=physics.MAX_BEND_QUERIES_PER_UPDATE-self.discoveryQueries
    local reserved=0
    for _,c in pairs(self.pending) do if c.feature then reserved=2; break end end
    local function query(a,b,r,key)
        if remaining<=0 then return nil end
        remaining=remaining-1; self:bump(key or "bendProbeQueries")
        return self.query(a,b,r)
    end
    local live=self.chain:guides()
    local points=self.chain:points()
    local restLengths=self.chain:restLengths()
    local length=0
    for _,rest in ipairs(restLengths) do length=length+rest end
    for k,g in ipairs(live) do
        local entry=self.entries[g.id]
        -- The rope's end has reached its last bend: no material is left to
        -- wrap it, so the end slides off (R7.4). The unwrap test cannot see
        -- it, since the tail lies on the bend's plane. No query.
        if entry and k==#live and g.linkIndex==#restLengths and g.materialCoordinate~=nil
            and g.materialCoordinate>=length-END_RELEASE_MATERIAL then
            assert(self.chain:removeGuide(g.id))
            self.entries[g.id]=nil
            self:wake()
            self.cooldowns[#self.cooldowns+1]={position=entry.position,untilTime=now+physics.BEND_REINSERT_COOLDOWN}
            self.lastRelease="end_reached"
            self:bump("bendReleases"); self:bump("bendReleasesEndReached")
            entry=nil
        end
        if entry then
            entry.linkIndex=g.linkIndex
            if now-entry.lastCheck>=physics.BEND_RELEASE_INTERVAL and remaining>=3+reserved then
                entry.lastCheck=now
                local probe=entry.supportedProbe
                local result=query(probe.startPosition,probe.endPosition,0,"bendSupportRevalidationQueries")
                local support=result and physics.validateBendSupport({normal=entry.normal,
                    surfacePosition=entry.supportedSurfacePosition,evidence=entry.supportedEvidence},probe,result)
                if support and entry.outerProbe then
                    probe=entry.outerProbe
                    result=query(probe.startPosition,probe.endPosition,0,"bendSupportRevalidationQueries")
                    support=result and physics.validateBendSupport({normal=entry.outerNormal,
                        surfacePosition=entry.outerSurfacePosition,evidence=entry.outerEvidence},probe,result)
                end
                if result==nil then
                    self:wake()
                    entry.lostSupport=0; entry.clearStreak=0
                elseif not support then
                    self:wake()
                    entry.lostSupport=entry.lostSupport+1; entry.clearStreak=0
                    self:bump("bendReleaseLostSupportChecks")
                else
                    entry.lostSupport=0
                    local before=k>1 and live[k-1].position or points[1]
                    local after=k<#live and live[k+1].position or points[#points]
                    local side=physics.bendReleasePlaneDistance(entry.position,entry.normal,after)
                    if physics.bendReleaseCrossedPlane(entry.wrappedPlaneSide,side) then
                        local ray=query(before,after,physics.COLLISION_RADIUS,"bendReleaseQueries")
                        local blocked=ray and physics.bendChordBlocked(before,after,ray,physics.COLLISION_RADIUS)
                        if blocked==false then
                            entry.clearStreak=entry.clearStreak+1; self:bump("bendReleaseClearChecks")
                        else
                            entry.clearStreak=0
                            if blocked then self:bump("bendReleaseBlocked") end
                        end
                    else entry.clearStreak=0; self:bump("bendReleasePlaneHeld") end
                end
                if entry.lostSupport>=physics.BEND_RELEASE_CLEAR_CHECKS or entry.clearStreak>=physics.BEND_RELEASE_CLEAR_CHECKS then
                    assert(self.chain:removeGuide(g.id))
                    self.entries[g.id]=nil
                    self:wake()
                    self.cooldowns[#self.cooldowns+1]={position=entry.position,untilTime=now+physics.BEND_REINSERT_COOLDOWN}
                    self.lastRelease=entry.lostSupport>=physics.BEND_RELEASE_CLEAR_CHECKS and "support_lost" or "unwrapped"
                    self:bump("bendReleases")
                end
            end
        end
    end
    local cooldowns={}
    for _,c in ipairs(self.cooldowns) do if c.untilTime>now then cooldowns[#cooldowns+1]=c end end
    self.cooldowns=cooldowns
    local count=0; for _ in pairs(self.entries) do count=count+1 end
    local prepared
    for i,c in pairs(self.pending) do if c.feature then prepared=i; break end end
    if (prepared and remaining>=2 or not self.discoveryAttempted
        and remaining>=physics.MAX_BEND_DISCOVERY_QUERIES) and count<physics.MAX_BEND_PINS then
        local indices={}
        for i in pairs(self.pending) do indices[#indices+1]=i end
        table.sort(indices,function(a,b)
            local aa=(a-self.cursor)%self.chain:segmentCount()
            local bb=(b-self.cursor)%self.chain:segmentCount()
            return aa<bb
        end)
        for _,i in ipairs(indices) do
            local candidate=self.pending[i]
            self.cursor=i%self.chain:segmentCount()+1
            local feature,err
            if prepared then
                if i~=prepared then candidate=self.pending[prepared]; i=prepared end
                feature=candidate.feature
                for _,chord in ipairs({{points[i],feature.position},{feature.position,points[i+1]}}) do
                    local ray=query(chord[1],chord[2],physics.COLLISION_RADIUS)
                    if not ray or physics.bendChordBlocked(chord[1],chord[2],ray,physics.COLLISION_RADIUS)~=false then
                        feature=nil;err="bend_incident_chord_changed";break
                    end
                end
            else feature,err=physics.findClearBend(candidate,points[i],points[i+1],query) end
            if feature then
                for _,g in pairs(self.entries) do
                    if physics.distance(g.position,feature.position)<physics.BEND_DUPLICATE_DISTANCE then err="duplicate_guide" end
                end
                for _,c in ipairs(cooldowns) do
                    if physics.distance(c.position,feature.position)<physics.BEND_DUPLICATE_DISTANCE then err="bend_cooldown" end
                end
                local side=physics.bendPlaneSide(physics.bendReleasePlaneDistance(feature.position,feature.normal,points[#points]))
                if side==nil then err="bend_downstream_on_plane" end
                if not err then
                    self.serial=self.serial+1
                    local id="guide:"..self.serial
                    local added,add_error=self.chain:addGuide(id,i,feature.position,{
                        staticFriction=physics.BEND_STATIC_FRICTION,dynamicFriction=physics.BEND_DYNAMIC_FRICTION})
                    if added then
                        feature.id=id; feature.linkIndex=i; feature.lastCheck=now
                        feature.wrappedPlaneSide=side; feature.lostSupport=0; feature.clearStreak=0
                        self.entries[id]=feature; self:bump("bendInsertions"); self.lastRejection=nil
                        self:wake()
                    else err=add_error end
                end
            end
            if err then self.lastRejection=err; self:bump("bendInsertionRejections") end
            break -- One discovery attempt per update; next index rotates fairly.
        end
    end
    if not self.discoveryAttempted then self.cursor=1 end
    self.discoveryQueries=0; self.discoveryAttempted=false
    self.pending={}
end

-- F15's rule C (PROPOSAL R2.2, R3.4), observed at frame ends on the solver's
-- own clock: each completed fixed step holds its frame's end pose, so a frame
-- with no step adds nothing and a hitch's dropped time is never observed. The
-- last two whole spans of steps are kept as running sums, one per point. The
-- history outlives a restart: the means look back across it.
local SPAN_STEPS=math.floor(physics.ROPE_REST_MEAN_SPAN/physics.FIXED_STEP+0.5)
local WINDOW_STEPS=math.floor(physics.ROPE_REST_SECONDS/physics.FIXED_STEP+0.5)
local function separation(a,b)
    local x,y,z=a.x-b.x,a.y-b.y,a.z-b.z
    return math.sqrt(x*x+y*y+z*z)
end
-- Reliable sleep's trend test (PROPOSAL R7.1 as R8.1, R8.2 and R8.6 revise
-- it), on rule C's observations: each completed step adds its frame's end
-- pose to the open block's sums, one per point. At each block's end, once
-- TREND_HISTORY_BLOCKS blocks are whole, each point's step-weighted mean over
-- the last span is compared with its mean over the span that ended a
-- separation earlier (the travel), and the last span's poses with that last
-- mean (the jitter). The knot is left out. Equality passes, with no
-- tolerance.
local TREND_BLOCK_STEPS=math.floor(physics.ROPE_REST_TREND_BLOCK/physics.FIXED_STEP+0.5)
local TREND_SPAN_BLOCKS=math.floor(physics.ROPE_REST_TREND_SPAN/physics.ROPE_REST_TREND_BLOCK+0.5)
local TREND_SEPARATION_BLOCKS=math.floor(physics.ROPE_REST_TREND_SEPARATION/physics.ROPE_REST_TREND_BLOCK+0.5)
local TREND_HISTORY_BLOCKS=TREND_SPAN_BLOCKS+TREND_SEPARATION_BLOCKS
local TREND_SPAN_STEPS=TREND_SPAN_BLOCKS*TREND_BLOCK_STEPS
local TREND_TRAVEL=physics.ROPE_REST_TREND_SPEED*physics.ROPE_REST_TREND_SEPARATION
local function newTrend() return {blocks={},block=nil,poses={},cursor=0,streak=0,lastMean=nil,travel=nil,jitter=nil} end
-- awakeSteps is the awake clock (R7.2): the completed steps observed since
-- the controller was made or its history restarted, the owner's "time awake
-- and not held".
local function newStillness()
    return {history={},steps=0,reference=nil,elapsed=0,maxDrift=0,trend=newTrend(),supportFrames={},awakeSteps=0}
end
-- Reliable sleep's history (R7.2) restarts when a sleep ends and when the
-- contact mode changes: the trend's blocks, poses, streak and last mean,
-- the support frames and the awake clock. Rule C's own history is kept
-- (R3.2).
function Guides:restartHistory()
    local window=self.stillness
    if window then window.trend=newTrend(); window.supportFrames={}; window.awakeSteps=0 end
end
local function accumulate(sum,pose,sign)
    for i,q in ipairs(pose) do
        local s=sum[i]
        s.x=s.x+sign*q.x; s.y=s.y+sign*q.y; s.z=s.z+sign*q.z
    end
end
local function recordStep(window,pose)
    if not window.recent then
        window.recent,window.older={},{}
        for i=1,#pose do window.recent[i]={x=0,y=0,z=0}; window.older[i]={x=0,y=0,z=0} end
    end
    local capacity=2*SPAN_STEPS
    local total=window.steps+1
    local slot=(total-1)%capacity+1
    if total>capacity then accumulate(window.older,window.history[slot],-1) end
    if total>SPAN_STEPS then
        local leaving=window.history[(total-SPAN_STEPS-1)%capacity+1]
        accumulate(window.recent,leaving,-1); accumulate(window.older,leaving,1)
    end
    accumulate(window.recent,pose,1)
    window.history[slot]=pose; window.steps=total
end
-- Each point's mean over the last whole span against its mean over the span
-- before. False until both spans are whole.
local function meansSteady(window)
    if window.steps<2*SPAN_STEPS then return false end
    local limit=physics.ROPE_REST_MEAN_SPEED*physics.ROPE_REST_MEAN_SPAN*SPAN_STEPS
    for i,recent in ipairs(window.recent) do
        if separation(recent,window.older[i])>limit then return false end
    end
    return true
end
-- Each point's step-weighted mean over the span of blocks that ends at last.
local function spanMean(blocks,last)
    local mean,steps={},0
    for index=last-TREND_SPAN_BLOCKS+1,last do
        local block=blocks[index]
        steps=steps+block.steps
        for point,sum in ipairs(block.sums) do
            local total=mean[point]
            if not total then total={x=0,y=0,z=0}; mean[point]=total end
            total.x,total.y,total.z=total.x+sum.x,total.y+sum.y,total.z+sum.z
        end
    end
    for _,total in ipairs(mean) do total.x,total.y,total.z=total.x/steps,total.y/steps,total.z/steps end
    return mean
end
-- A block's evaluation: false until the history is whole. Its travel, jitter
-- and mean are kept as the last evaluation's.
local function evaluateTrend(trend)
    local blocks=trend.blocks
    if #blocks<TREND_HISTORY_BLOCKS then return false end
    local mean=spanMean(blocks,#blocks)
    local back=spanMean(blocks,#blocks-TREND_SEPARATION_BLOCKS)
    local travel,jitter=0,0
    for point=2,#mean do travel=math.max(travel,separation(mean[point],back[point])) end
    local previous
    for _,pose in ipairs(trend.poses) do
        -- A frame of several steps holds its one pose in several slots.
        if pose~=previous then
            for point=2,#pose do jitter=math.max(jitter,separation(pose[point],mean[point])) end
            previous=pose
        end
    end
    trend.travel,trend.jitter,trend.lastMean=travel,jitter,mean
    return travel<=TREND_TRAVEL and jitter<=physics.ROPE_REST_TREND_JITTER
end
-- Observes a frame's completed steps (R8.1), then checks its pose against the
-- last evaluated mean (R8.2): a point more than the jitter away fails as an
-- evaluation does. A failure this frame returns the streak to 0. Returns
-- whether the trend failed this frame.
local function observeTrend(trend,pose,steps)
    local failed=false
    for _=1,steps do
        local block=trend.block
        if not block then
            block={sums={},steps=0}
            for point=1,#pose do block.sums[point]={x=0,y=0,z=0} end
            trend.block=block
        end
        for point,q in ipairs(pose) do
            local sum=block.sums[point]
            sum.x,sum.y,sum.z=sum.x+q.x,sum.y+q.y,sum.z+q.z
        end
        block.steps=block.steps+1
        trend.cursor=trend.cursor%TREND_SPAN_STEPS+1
        trend.poses[trend.cursor]=pose
        if block.steps==TREND_BLOCK_STEPS then
            trend.block=nil
            trend.blocks[#trend.blocks+1]=block
            if #trend.blocks>TREND_HISTORY_BLOCKS then table.remove(trend.blocks,1) end
            if evaluateTrend(trend) then trend.streak=trend.streak+1 else failed=true end
        end
    end
    local mean=trend.lastMean
    if mean and not failed then
        for point=2,#pose do
            if separation(pose[point],mean[point])>physics.ROPE_REST_TREND_JITTER then failed=true; break end
        end
    end
    if failed then trend.streak=0 end
    return failed
end

-- An awake rope's wake (the guides' own changes) keeps the history; a sleep's
-- end restarts it: nothing was observed while asleep, and the world may have
-- changed (R7.2).
function Guides:wake(reason)
    local window=self.stillness
    if self.sleeping then
        self:bump("ropeWakeups")
        self:restartHistory()
    end
    self.sleeping=false; self.restReady=false; self.restQualifiedBy=nil; self.auditState=nil
    if window then window.reference=nil; window.elapsed=0 end
    self.restSupports=nil
    self.lastRestRejection=reason
end

-- The support evidence (R7.3, revising R2.3): every contact plane of the
-- support frames, merged when their normals and positions agree (the later
-- kept), at most limit (ROPE_REST_MAX_WITNESSES). False once over it.
local PLANE_MERGE_DOT,PLANE_MERGE_DISTANCE=0.999,0.5
local function mergePlanes(planes,incoming,limit)
    limit=limit or physics.ROPE_REST_MAX_WITNESSES
    for _,plane in ipairs(incoming) do
        local merged=false
        for index,old in ipairs(planes) do
            local n,m=old.normal,plane.normal
            if n.x*m.x+n.y*m.y+n.z*m.z>=PLANE_MERGE_DOT
                and separation(old.position,plane.position)<=PLANE_MERGE_DISTANCE then
                planes[index]=plane; merged=true; break
            end
        end
        if not merged then
            if #planes>=limit then return false end
            planes[#planes+1]=plane
        end
    end
    return true
end
-- The support frames (R7.3): each observed frame's contact planes (BeamFX's
-- copies) with its completed steps, the latest whole frames that cover
-- SUPPORT_SPAN_STEPS. A bare contact flickers (R2.1): at an edge most frames
-- show no plane.
local SUPPORT_SPAN_STEPS=math.floor(physics.ROPE_REST_SUPPORT_SPAN/physics.FIXED_STEP+0.5)
local function keepSupportFrame(window,planes,steps)
    local frames=window.supportFrames
    frames[#frames+1]={planes=planes,steps=steps}
    local first,covered=#frames+1,0
    while first>1 and covered<SUPPORT_SPAN_STEPS do
        first=first-1; covered=covered+frames[first].steps
    end
    if first>1 then
        local kept={}
        for index=first,#frames do kept[#kept+1]=frames[index] end
        window.supportFrames=kept
    end
end
-- The refusals of a window's evidence or of a qualified window's candidate,
-- counted by reason for the status line (R2.8); stillness's own misses are
-- not.
local COUNTED_REFUSALS={support_limit=true,route_limit=true,uncertain_route=true,uncertain_support=true,
    sample_refused=true,sample_not_sent=true,sample_not_current=true}
-- Rule C's half (R2.2): its window restarts from the current pose, and the
-- reference never moves with the rope.
local function restartRuleC(window,pose)
    window.reference=pose; window.elapsed=0; window.maxDrift=0
end
-- A refusal restarts rule C's window and the trend's streak (R7.1); the
-- trend's history and the support frames are kept.
function Guides:restartRest(pose,reason)
    local window=self.stillness
    restartRuleC(window,pose)
    window.trend.streak=0
    self.restSupports=nil
    if reason then self.lastRestRejection=reason end
    if COUNTED_REFUSALS[reason] then self:bump("ropeRestRefused_"..reason) end
end
-- Observation stops while sleep is disabled, so its history is no longer the
-- rope's.
function Guides:forgetStillness()
    if self.stillness and self.stillness.steps>0 then self.stillness=nil end
end
-- How long the current window has held, in simulated seconds, and the
-- farthest any point has strayed from its reference in it.
function Guides:restStillTime()
    return self.stillness and self.stillness.elapsed*physics.FIXED_STEP or 0
end
function Guides:restLargestDrift()
    return self.stillness and self.stillness.maxDrift or 0
end
-- The awake clock in simulated seconds (R7.2), and the trend's last
-- evaluation (R7.8): its travel and jitter, nil before the first, and its
-- streak in the blocks' seconds.
function Guides:restAwakeTime()
    return self.stillness and self.stillness.awakeSteps*physics.FIXED_STEP or 0
end
function Guides:restTrendTravel()
    return self.stillness and self.stillness.trend.travel or nil
end
function Guides:restTrendJitter()
    return self.stillness and self.stillness.trend.jitter or nil
end
function Guides:restTrendHeld()
    return self.stillness and self.stillness.trend.streak*physics.ROPE_REST_TREND_BLOCK or 0
end

-- One support witness's probe in one domain (R3.1): the physical domain is
-- the solver's own sphere sweep, from WITNESS_REACH outside the plane's point
-- to WITNESS_REACH inside it along its normal; the rendering domain is
-- today's thin ray. Both are judged against the surface CLEARANCE below the
-- point.
local CLEARANCE=physics.COLLISION_RADIUS+physics.COLLISION_SKIN
local WITNESS_REACH=0.5
local function witnessProbe(plane,domain)
    local q,n=plane.position,plane.normal
    local function along(t) return {x=q.x+n.x*t,y=q.y+n.y*t,z=q.z+n.z*t} end
    local probe={domain=domain,normal=n,surfacePosition=along(-CLEARANCE),startPosition=along(WITNESS_REACH)}
    if domain=="physical" then
        probe.endPosition,probe.radius=along(-WITNESS_REACH),CLEARANCE
    else
        probe.endPosition,probe.radius=along(-(CLEARANCE+WITNESS_REACH)),0
    end
    return probe
end
-- A witness checked in its own domain against its fixed reference: its
-- normal, its surface and, once admitted, its evidence (R3.7). A miss, a
-- refusal or a malformed answer never backs it; a hit must pass
-- validateBendSupport. A pass is no evidence that the sweep started clear
-- of every surface: Bullet can answer a sweep that starts in contact.
function Guides:checkWitness(probe)
    local result,reason,detail=self.witness(probe.domain,probe.startPosition,probe.endPosition,probe.radius)
    if not result then return false,reason or "witness_unanswered",detail end
    local supported,why=physics.validateBendSupport(probe,probe,result)
    if not supported then return false,why end
    return true,nil,result
end
-- The physical witness when it matches, else with rendering rays the
-- rendering one (R2.3). A fault in either domain refuses the plane.
function Guides:witnessSupport(plane)
    for _,domain in ipairs(self.rendering and {"physical","render"} or {"physical"}) do
        local probe=witnessProbe(plane,domain)
        local supported,_,detail=self:checkWitness(probe)
        if supported then
            probe.evidence=type(detail)=="table" and detail.evidence or nil
            return probe
        end
        if type(detail)=="table" and detail.kind=="fault" then return nil end
    end
    return nil
end

-- The route proof's refused chord for the status line (survey 2's
-- diagnostic, 2026-10-21): its hit's object, position, normal, place along
-- the chord and domain, or why it has none, then its ends (a refused pose is
-- never published, live check 5).
local function describeRouteRefusal(index,count,from,to,ray,why)
    local head=string.format("chord %d of %d (%.1f long): ",index,count,separation(from,to))
    local ends=string.format("; from (%.2f, %.2f, %.2f) to (%.2f, %.2f, %.2f)",from.x,from.y,from.z,to.x,to.y,to.z)
    if not ray then return head.."no answer ("..tostring(why)..")"..ends end
    local q,n=ray.hitPos,ray.hitNormal
    if not ray.hit or not q or not n then return head.."blocked without a hit ("..tostring(why)..")"..ends end
    local d={x=to.x-from.x,y=to.y-from.y,z=to.z-from.z}
    local along=((q.x-from.x)*d.x+(q.y-from.y)*d.y+(q.z-from.z)*d.z)/math.max(d.x*d.x+d.y*d.y+d.z*d.z,1e-12)
    return head..string.format("hit %s at (%.0f, %.0f, %.0f), normal (%.2f, %.2f, %.2f), %.2f along, %s",
        ray.hitObject and tostring(ray.hitObject) or "no object",q.x,q.y,q.z,n.x,n.y,n.z,along,
        ray.evidence and ray.evidence.provenance or "physical")..ends
end

-- Observes the rope at a frame's end and, when admit (the frame's sample slot
-- is due, R3.3) and either test qualifies (R7.1), proves the pose's route and
-- witnesses its supports. Returns that provisional candidate; it never puts
-- the rope to sleep (PLAYER commits it, commitRest, once its sample is
-- proved). restQualifiedBy names the test that qualified this frame, or a
-- sleeping rope's.
function Guides:considerRest(dt,admit)
    self.restReady=false
    if not self.sleeping then self.restQualifiedBy=nil end
    if not Guides.sleepAllowed(self.mode) then
        self:wake("rest_disabled"); self:forgetStillness()
        return
    end
    if not self.sleepEnabled then
        self:wake("sleep_disabled"); self:forgetStillness()
        return
    end
    if dt<=0 then return end
    -- Asleep, the audit watches the rope instead.
    if self.sleeping then return end
    local points=self.chain:routedPoints()
    local steps=math.floor(dt/physics.FIXED_STEP+0.5)
    if steps<=0 then return end
    local pose=self.chain:points()
    self.stillness=self.stillness or newStillness()
    local window=self.stillness
    -- Every completed step is observed before anything can refuse (R8.1).
    for _=1,steps do recordStep(window,pose) end
    local trendFailed=observeTrend(window.trend,pose,steps)
    keepSupportFrame(window,self.chain:contactPlanes(),steps)
    window.awakeSteps=window.awakeSteps+steps
    local shortest=math.huge
    for _,rest in ipairs(self.chain:restLengths()) do shortest=math.min(shortest,rest) end
    if self.chain:diagnostics().constraintError>shortest*physics.ROPE_REST_MAX_LINK_ERROR_RATIO then
        self:restartRest(pose,"constraint_error"); return
    end
    local reference=window.reference
    if not reference then self:restartRest(pose); return end
    local drift,ruleC=0,true
    for i,q in ipairs(pose) do
        local away=separation(q,reference[i])
        if away>physics.ROPE_REST_ENVELOPE then ruleC=false end
        drift=math.max(drift,away)
    end
    window.maxDrift=math.max(window.maxDrift,drift)
    ruleC=ruleC and meansSteady(window)
    -- Either test qualifies the rope (R7.1): rule C's miss alone restarts its
    -- own half; both missing this frame is a refusal.
    if not ruleC then
        if trendFailed then self:restartRest(pose,"trend"); return end
        restartRuleC(window,pose)
    end
    if ruleC then window.elapsed=window.elapsed+steps end
    -- Rule C's full window wins a tie: stage 1's test, and the stricter (R8.6).
    local qualifiedBy
    if window.elapsed>=WINDOW_STEPS then qualifiedBy="rule_c"
    elseif window.trend.streak>=physics.ROPE_REST_TREND_HOLD then qualifiedBy="trend"
    else return end
    self.restReady=true; self.restQualifiedBy=qualifiedBy
    if not admit then return end
    -- Survey 2's diagnostic: every distinct contact plane of the support
    -- frames, counted before anything can refuse.
    local distinct={}
    for _,frame in ipairs(window.supportFrames) do mergePlanes(distinct,frame.planes,math.huge) end
    self.lastSupportCount=#distinct
    -- Certify one unchanged pose in this call. Spreading this admission test
    -- across moving frames would certify different geometries for each link.
    if #points>physics.MAX_REST_CERTIFICATION_QUERIES then self:restartRest(pose,"route_limit");return end
    for i=1,#points-1 do
        self:bump("ropeRestQueries")
        local ray,why=self.query(points[i],points[i+1],physics.ROUTE_PROOF_RADIUS)
        local blocked,blockedWhy
        if ray then blocked,blockedWhy=physics.bendChordBlocked(points[i],points[i+1],ray,physics.ROUTE_PROOF_RADIUS) end
        if not ray or blocked~=false then
            self.lastRouteRefusal=describeRouteRefusal(i,#points-1,points[i],points[i+1],ray,why or blockedWhy)
            self:restartRest(pose,"uncertain_route"); return
        end
    end
    -- The supports: the planes of the last ROPE_REST_SUPPORT_SPAN (R7.3), more
    -- than ROPE_REST_MAX_WITNESSES refused after the route proof, before any
    -- witness.
    local supports={}
    for _,frame in ipairs(window.supportFrames) do
        if not mergePlanes(supports,frame.planes) then self:restartRest(pose,"support_limit"); return end
    end
    local witnesses={}
    for _,plane in ipairs(supports) do
        self:bump("ropeRestWitnesses")
        local witness=self:witnessSupport(plane)
        if not witness then self:restartRest(pose,"uncertain_support"); return end
        witnesses[#witnesses+1]=witness
    end
    self:bump("ropeRestCandidates")
    return {pose=pose,route=points,witnesses=witnesses,qualifiedBy=qualifiedBy}
end
-- The candidate's sample was refused (R3.3): the rope stays awake, and rule
-- C's window and the trend's streak restart.
function Guides:refuseRest(reason)
    self:restartRest(self.chain:points(),reason)
end
-- The audit's tasks and what each costs at most, in engine queries
-- (R2.5, R3.4, R3.7): a chord is one sweep, and with rendering rays a
-- rendering ray and a terrain witness; a physical witness one sweep, a
-- rendering witness a ray and a terrain witness; a guide check both faces,
-- each a combined thin cast.
local function newTasks(self,route,witnesses,extra,now)
    local combined=self.rendering and 3 or 1
    local tasks={}
    for i=1,#route-1 do
        tasks[#tasks+1]={kind="chord",cost=combined,from=route[i],to=route[i+1]}
    end
    for _,witness in ipairs(witnesses) do
        tasks[#tasks+1]={kind="witness",cost=witness.domain=="physical" and 1 or 2,witness=witness}
    end
    for _,guide in ipairs(self.chain:guides()) do
        local entry=self.entries[guide.id]
        if entry then
            tasks[#tasks+1]={kind="guide",cost=combined*(entry.outerProbe and 2 or 1),entry=entry}
        end
    end
    for _,task in ipairs(extra or {}) do tasks[#tasks+1]=task end
    for _,task in ipairs(tasks) do
        assert(task.cost<=physics.ROPE_REST_QUERY_BUDGET,"an audit task must fit the frame's cap")
        task.visitedAt=now
    end
    return tasks
end
-- Puts the rope to sleep on its candidate (R2.4): the solver has not stepped
-- since the candidate was made, so its pose is the chain's. options.route is
-- the drawn route the audit watches (the candidate's routed points without
-- it), options.tasks PLAYER's own tasks (cost, check), options.now the time.
function Guides:commitRest(candidate,options)
    options=options or {}
    for index,point in ipairs(self.chain:points()) do
        assert(separation(point,candidate.pose[index])==0,"the sleep candidate's pose changed before its commit")
    end
    for index,velocity in ipairs(self.chain:velocities()) do
        assert(self.chain:addVelocity(index,{x=-velocity.x,y=-velocity.y,z=-velocity.z}))
    end
    self.restSupports=candidate.witnesses
    self.auditState={tasks=newTasks(self,options.route or candidate.route,candidate.witnesses,options.tasks,options.now or 0),
        cursor=1,maximumFrameCost=0}
    self.sleeping=true; self.lastRestRejection=nil; self:bump("ropeSleeps")
end

local function guideSupported(self,entry)
    local probe=entry.supportedProbe
    local result=self.query(probe.startPosition,probe.endPosition,0)
    local supported=result and physics.validateBendSupport({normal=entry.normal,
        surfacePosition=entry.supportedSurfacePosition,evidence=entry.supportedEvidence},probe,result)
    if supported and entry.outerProbe then
        probe=entry.outerProbe
        result=self.query(probe.startPosition,probe.endPosition,0)
        supported=result and physics.validateBendSupport({normal=entry.outerNormal,
            surfacePosition=entry.outerSurfacePosition,evidence=entry.outerEvidence},probe,result)
    end
    return supported==true
end
-- One task: true, or false with the wake's reason and the object, if any.
-- Any block, lost support, refusal or unknown answer is a finding.
function Guides:runAuditTask(task)
    if task.kind=="chord" then
        local ray=self.query(task.from,task.to,physics.ROUTE_PROOF_RADIUS)
        if ray and physics.bendChordBlocked(task.from,task.to,ray,physics.ROUTE_PROOF_RADIUS)==false then return true end
        return false,"route_changed",ray and ray.hitObject or nil
    elseif task.kind=="witness" then
        if self:checkWitness(task.witness) then return true end
        return false,"support_changed"
    elseif task.kind=="guide" then
        if guideSupported(self,task.entry) then return true end
        return false,"guide_support_changed"
    end
    return task.check()
end
-- One frame of the audit (R2.5, R3.4): its share of the tasks, the tasks
-- times the frame's time over ROPE_SLEEP_AUDIT_PERIOD rounded up, each
-- task's whole cost reserved under ROPE_REST_QUERY_BUDGET. A task that does
-- not fit goes first next frame; running out only delays it. A finding wakes
-- the rope at once. Returns true while asleep, else false, the reason and the
-- object.
function Guides:audit(dt,now)
    self.restReady=false
    local audit=self.auditState
    if not self.sleeping or not audit then return false,self.lastRestRejection end
    local tasks=audit.tasks
    if #tasks==0 or dt<=0 then return true end
    local share=math.min(#tasks,math.ceil(#tasks*dt/physics.ROPE_SLEEP_AUDIT_PERIOD-1e-9))
    local remaining,spent=physics.ROPE_REST_QUERY_BUDGET,0
    for _=1,share do
        local task=tasks[audit.cursor]
        if task.cost>remaining then break end
        remaining,spent=remaining-task.cost,spent+task.cost
        self:bump("ropeAuditTasks"); self:bump("ropeAuditReserved",task.cost)
        local supported,reason,object=self:runAuditTask(task)
        if not supported then
            audit.maximumFrameCost=math.max(audit.maximumFrameCost,spent)
            self.lastWakeObject=object
            self:wake(reason)
            return false,reason,object
        end
        task.visitedAt=now
        audit.cursor=audit.cursor%#tasks+1
    end
    audit.maximumFrameCost=math.max(audit.maximumFrameCost,spent)
    return true
end
-- The audit's freshness for the status line (R3.4): its tasks, the oldest
-- task's age, how many are overdue, one cycle's cost and the most a frame
-- has spent. Nil while awake.
function Guides:auditStatus(now)
    local audit=self.auditState
    if not self.sleeping or not audit then return nil end
    local oldest,overdue,cost=0,0,0
    for _,task in ipairs(audit.tasks) do
        local age=now-task.visitedAt
        oldest=math.max(oldest,age)
        if age>physics.ROPE_SLEEP_AUDIT_PERIOD+1e-9 then overdue=overdue+1 end
        cost=cost+task.cost
    end
    return {tasks=#audit.tasks,oldestAge=oldest,overdue=overdue,cycleCost=cost,maximumFrameCost=audit.maximumFrameCost}
end
return Guides
