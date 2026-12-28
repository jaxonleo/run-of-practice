import React, { useState, useRef, useEffect } from "react";
import { useNavigate } from "react-router-dom";
import { uid, sportNote, TEAM_COLORS, nextTeamColor, POSITIONS_BY_SPORT, HAND_FIELDS_BY_SPORT, HAND_LABELS } from "../constants.js";
import { createTeam, orgCreateTeam, updateTeam, archiveTeam, setTeamLocations, createPlayer, inviteTeamStaff, updateStaff, editTeamInvite, createAsset, updateAsset, setAssetLocations, setAssetTeamAvailability, createDrill, updateDrill, createSkillTag, createLocation, createOrgLocation, updateLocation, setLocationTeamAvailability, createSublocation, updateSublocation, fetchStaffSuggestions, createCatalogDrill, updateCatalogDrill, createCatalogAsset, createGlobalSkillTag, canCreatePersonalDrill } from "../supabase.js";
import { AutoTextarea, EquipmentPickerPill, equipmentPickerAssets } from "./ActivityConfigs.jsx";
import { LocationChips } from "./NewLibraryScreen.jsx";
import { EntitlementLockedMessage } from "./EntitlementNotice.jsx";
import { useEntitlements, useTeamEntitlements, underLimit } from "../entitlements.js";
import { catalogIdForError, parseEntitlementError } from "../upsellCatalog.js";

const SPORTS=["Basketball","Soccer","Baseball","Lacrosse","Football","Softball","Volleyball","Hockey","Tennis","Swimming","General","Other"];
const STAFF_ROLES=["Head Coach","Assistant Coach"];

// Chip-grid picker for a sport's fixed position list, falling back to a
// freeform text input for sports with no defined list (Tennis, General,
// Other, ...) so those rosters aren't blocked from recording anything.
export function PositionPicker({sport,value,onChange}){
  const options=POSITIONS_BY_SPORT[sport]||[];
  const toggle=pos=>{const has=value.includes(pos);onChange(has?value.filter(x=>x!==pos):[...value,pos]);};
  if(!options.length)return(<div className="fld"><label className="lbl">Positions</label><input className="inp" placeholder="e.g. Forward, Midfielder" value={value.join(", ")} onChange={e=>onChange(e.target.value.split(",").map(x=>x.trim()).filter(Boolean))}/></div>);
  return(<div className="fld"><label className="lbl">Positions</label>
    <div style={{display:"flex",flexWrap:"wrap",gap:6}}>
      {options.map(pos=>(<button key={pos} type="button" className={"fchip"+(value.includes(pos)?" on":"")} onClick={()=>toggle(pos)}>{pos}</button>))}
    </div>
  </div>);
}

// One button row per applicable hand field (Bats/Throws for baseball,
// just Throws for football, none at all for sports where it doesn't
// matter) -- see HAND_FIELDS_BY_SPORT for which sports get which fields.
export function HandednessPicker({sport,value,onChange}){
  const fields=HAND_FIELDS_BY_SPORT[sport]||[];
  if(!fields.length)return null;
  return(<div className="fld"><label className="lbl">Handedness</label>
    <div style={{display:"flex",flexDirection:"column",gap:8}}>
      {fields.map(f=>(<div key={f.key}>
        <div style={{fontSize:11,color:"var(--text-dim)",marginBottom:4}}>{f.label}</div>
        <div style={{display:"flex",gap:6}}>
          {f.options.map(opt=>(<button key={opt} type="button" className={"seg"+(value[f.key]===opt?" on":"")} onClick={()=>onChange(f.key,value[f.key]===opt?"":opt)}>{HAND_LABELS[opt]}</button>))}
        </div>
      </div>))}
    </div>
  </div>);
}

// Tracks window.visualViewport's height so a bottom-sheet modal can size
// itself to the actually-visible area instead of the full layout viewport.
// Real gap found: on mobile, opening the on-screen keyboard to search skill
// tags didn't shrink the modal at all (100dvh doesn't reliably follow the
// keyboard across browsers for position:fixed content), so the search
// results sat partly or fully underneath the keyboard.
function useVisualViewportHeight(){
  const [h,setH]=useState(()=>(typeof window!=="undefined"&&window.visualViewport)?window.visualViewport.height:(typeof window!=="undefined"?window.innerHeight:0));
  useEffect(()=>{
    if(typeof window==="undefined"||!window.visualViewport)return;
    const vv=window.visualViewport;
    const update=()=>setH(vv.height);
    update();
    vv.addEventListener("resize",update);
    return()=>vv.removeEventListener("resize",update);
  },[]);
  return h;
}

// Closed by default: shows only the selected tags as removable chips plus an
// "Add/Edit" button that opens the full category-grouped, searchable picker
// in an overlay. A flat always-open pill grid stopped scaling once a coach's
// tag set grew past a handful of categories (56 seeded tags across 7
// categories x2 sports) -- most of that space was pills the coach hadn't
// picked and never would for this particular drill.
// catalogId set = editing/adding a public-catalog drill -- spec §2.4, these
// may only carry scope='global' tags (never a personal/org one that would
// be invisible to other viewers), and new tags added here go global too.
// initialOpen = jump straight to the category-grouped picker sheet on mount
// (the live-practice "No skill tag yet. Tap to add one." reminder in
// CommandScreen uses this so the coach doesn't have to tap a second time).
export function SkillTagPicker({data,coachId,sport,selectedIds,onChange,refreshLibrary,catalogId,initialOpen}){
  const [open,setOpen]=useState(!!initialOpen);
  const [search,setSearch]=useState("");
  const [newTagCategoryId,setNewTagCategoryId]=useState("");
  const vpHeight=useVisualViewportHeight();
  const cats=(data.skillCategories||[]).filter(c=>c.sport===sport&&!c.archived_at);
  if(cats.length===0)return null;
  const allTags=(data.skillTags||[]).filter(t=>!catalogId||t.scope==="global");
  const selectedTags=selectedIds.map(id=>allTags.find(t=>t.id===id)).filter(Boolean);
  const toggleTag=id=>{const has=selectedIds.includes(id);onChange(has?selectedIds.filter(x=>x!==id):[...selectedIds,id]);};
  const q=search.trim().toLowerCase();
  // Direct feedback: search and "add a new tag" used to be two separate
  // fields, with Add sitting in its own row below every category's chip
  // list -- easy to lose track of on a long tag set, and easy to tap the
  // sheet's own Done button (right at the top) instead of Add by mistake,
  // silently discarding whatever was typed. One field now does both: if
  // nothing existing matches exactly, an "+ Add" affordance appears right
  // underneath the search box itself, always visible without scrolling
  // past the results (also fixes the on-screen-keyboard visibility
  // complaint -- there's no longer a text field buried at the bottom of a
  // long scrollable list for the keyboard to cover).
  const exactMatch=q?allTags.find(t=>t.name.toLowerCase()===q):null;
  const canAddNew=q.length>0&&!exactMatch;
  const addTag=async()=>{
    if(!canAddNew)return;
    const catId=newTagCategoryId||(cats[0]&&cats[0].id);
    if(!catId)return;
    const{data:newTag}=catalogId
      ?await createGlobalSkillTag({categoryId:catId,name:search.trim()})
      :await createSkillTag(coachId,{categoryId:catId,name:search.trim()});
    if(newTag)onChange([...selectedIds,newTag.id]);
    setSearch("");
    await refreshLibrary();
  };
  // Direct feedback: a typed-but-never-added tag ("Done" tapped before
  // "Add") used to vanish silently with no warning. Route every way out of
  // this sheet through one confirm check instead.
  const tryClose=()=>{
    if(canAddNew&&!window.confirm("You typed \""+search.trim()+"\" but haven't added it as a skill tag yet. Leave without adding it?"))return;
    setOpen(false);
  };
  return(<div className="fld"><label className="lbl">Skill Tags</label>
    <div style={{fontSize:11,color:"var(--text-dim)",marginBottom:6,lineHeight:1.4}}>Tagging skills helps power Goals &amp; Insights and reporting on what your team actually practices.</div>
    <div style={{display:"flex",flexWrap:"wrap",gap:6}}>
      {selectedTags.map(t=>(<span key={t.id} className="fchip tag">
        {t.name}
        <button type="button" onClick={()=>toggleTag(t.id)} aria-label={"Remove "+t.name} style={{background:"none",border:"none",color:"#fff",cursor:"pointer",fontSize:15,lineHeight:1,padding:"2px 4px"}}>&times;</button>
      </span>))}
      <button type="button" className="btn ghost bxs" onClick={()=>setOpen(true)}>{selectedTags.length?"Edit":"+ Add"} Skill Tags</button>
    </div>
    {/* height/bottom overrides here (rather than the default full-inset
        .movly) pin this sheet to window.visualViewport's actual visible
        height -- with the on-screen keyboard open for the search input,
        that's the area above the keyboard, not the full layout viewport,
        so results no longer end up hidden underneath it. */}
    {open&&(<div className="movly" style={{zIndex:300,height:vpHeight?vpHeight+"px":undefined,bottom:"auto"}} onClick={e=>{if(e.target===e.currentTarget)tryClose();}}>
      <div className="modal" style={{maxHeight:vpHeight?Math.round(vpHeight*0.92)+"px":undefined}}>
        <div style={{display:"flex",alignItems:"center",justifyContent:"space-between",marginBottom:12}}>
          <div style={{fontFamily:"Barlow Condensed,sans-serif",fontSize:18,fontWeight:900}}>Skill Tags</div>
          <button type="button" className="btn ghost bxs" onClick={tryClose}>Done</button>
        </div>
        <input className="inp" autoFocus placeholder={catalogId?"Search or add a global tag...":"Search or add a skill..."} value={search} onChange={e=>setSearch(e.target.value)} onKeyDown={e=>{if(e.key==="Enter"&&canAddNew)addTag();}} style={{marginBottom:canAddNew?8:14}}/>
        {canAddNew&&<div style={{display:"flex",gap:6,marginBottom:14}}>
          <select className="sel" style={{maxWidth:130,flexShrink:0}} value={newTagCategoryId||cats[0].id} onChange={e=>setNewTagCategoryId(e.target.value)}>
            {cats.map(c=><option key={c.id} value={c.id}>{c.name}</option>)}
          </select>
          <button type="button" className="btn primary bxs" style={{flex:1}} onClick={addTag}>+ Add "{search.trim()}"</button>
        </div>}
        {cats.map(cat=>{
          const tags=allTags.filter(t=>t.categoryId===cat.id&&(!q||t.name.toLowerCase().includes(q)));
          if(tags.length===0)return null;
          return(<div key={cat.id} style={{marginBottom:10}}>
            <div style={{fontSize:11,fontWeight:700,color:"var(--text-dim)",textTransform:"uppercase",letterSpacing:".06em",marginBottom:4}}>{cat.name}</div>
            <div style={{display:"flex",flexWrap:"wrap",gap:6}}>
              {tags.map(t=>(<button key={t.id} type="button" className={"fchip"+(selectedIds.includes(t.id)?" on":"")} onClick={()=>toggleTag(t.id)}>{t.name}</button>))}
            </div>
          </div>);
        })}
        <button type="button" className="btn primary bmd bfull" style={{marginTop:14}} onClick={tryClose}>Done</button>
      </div>
    </div>)}
  </div>);
}

function DurStepper({value,min,onChange,step}){
  const s=step||1;
  const mn=min||1;
  return (<div style={{display:"flex",alignItems:"center",gap:0,border:"1.5px solid var(--border)",borderRadius:"var(--radius-md)",overflow:"hidden",background:"#fff"}}>
      <button onClick={()=>onChange(Math.max(mn,value-s))} style={{width:40,height:40,border:"none",background:"var(--surface-soft)",color:"var(--ink-soft)",fontSize:20,fontWeight:700,cursor:"pointer",flexShrink:0,display:"flex",alignItems:"center",justifyContent:"center"}}>-</button>
      <div style={{flex:1,textAlign:"center",fontFamily:"DM Mono,monospace",fontSize:15,fontWeight:600,color:"var(--ink)"}}>{value}m</div>
      <button onClick={()=>onChange(value+s)} style={{width:40,height:40,border:"none",background:"var(--surface-soft)",color:"var(--ink-soft)",fontSize:20,fontWeight:700,cursor:"pointer",flexShrink:0,display:"flex",alignItems:"center",justifyContent:"center"}}>+</button>
    </div>
  );
}

export default function ModalLayer({modal,data,closeModal,refreshTeams,refreshLibrary,refreshPlanning,coachId}){
  const navigate=useNavigate();
  const [confirmDeleteTeam,setConfirmDeleteTeam]=useState(false);
  const [deletingTeam,setDeletingTeam]=useState(false);
  // A single-sport coach always gets that sport as the default for a new
  // drill, full stop -- not just when their library happens to be empty.
  // A multi-sport coach (or one with no team yet) falls back to whatever
  // sport was on the drill they most recently added, same as before.
  const mySports=[...new Set((data.teams||[]).map(t=>t.sport).filter(Boolean))];
  const defaultSport=()=>{
    if(mySports.length===1)return mySports[0];
    const lib=data.activityLibrary||[];
    if(lib.length>0)return lib[lib.length-1].sport||"Basketball";
    return mySports[0]||"Basketball";
  };
  const lastSportRef=useRef(defaultSport());
  // Sport dropdown order for the drill form: sports the coach actually has
  // teams for first (so the common case is at the top of the list), then
  // whatever's left of the full sport list, in its existing order.
  const orderedSports=[...mySports,...SPORTS.filter(s=>!mySports.includes(s))];
  const playerTeamId=modal.type==="addPlayer"?modal.payload.teamId:null;
  const playerTeam=playerTeamId?(data.teams||[]).find(t=>t.id===playerTeamId):null;
  const playerSport=(playerTeam&&playerTeam.sport)||"General";
  const activity=modal.type==="editActivity"?modal.payload.activity:null;
  // Public-library authoring: editing an existing catalog drill carries its
  // own source_catalog_id; adding a brand-new one only knows "this is going
  // into the public library" (isPublicLibrary), and resolves which sport's
  // catalog once the Sport field below is set, since one catalog exists per
  // sport (spec §2.2). Recomputed on every render since f.sport is state.
  const isPublicLibraryAdd=modal.type==="addActivity"&&modal.payload&&modal.payload.isPublicLibrary;
  const location=modal.type==="editLocation"?modal.payload.location:null;
  const sublocation=modal.type==="editSublocation"?modal.payload.sublocation:null;
  // Direct feedback: adding/editing an area with no sense of which location
  // it belongs to (or what's already there) made a duplicate name an easy
  // mistake -- both addSublocation and editSublocation now carry the full
  // location object (not just its id) so the modal can show "for {name}"
  // plus the location's other existing areas as a quick dedupe check.
  const sublocationLocation=(modal.type==="addSublocation"||modal.type==="editSublocation")?modal.payload.location:null;
  const editTeamData=modal.type==="editTeam"?modal.payload.team:null;
  const asset=modal.type==="editAsset"?modal.payload.asset:null;
  const coach=modal.type==="editCoach"?modal.payload.coach:null;
  const editingInvite=modal.type==="editInvite"?modal.payload.invite:null;
  const [f,setF]=useState(()=>{
    if(modal.type==="addPlayer")return{firstName:"",lastName:"",jersey:"",notes:"",positions:[],bats:"",throws:""};
    if(activity){
      lastSportRef.current=activity.sport||"Basketball";
      return{
        name:activity.name,
        sport:activity.sport||"Basketball",
        duration:activity.duration,
        description:activity.description||"",
        coachingPoints:activity.coachingPoints||"",
        equipment:Array.isArray(activity.equipment)?activity.equipment:[],
        grouping:activity.grouping||"whole",
        numGroups:activity.numGroups||2,
        skillTagIds:Array.isArray(activity.skillTagIds)?activity.skillTagIds:[],
      };
    }
    if(location)return{name:location.name,availableToTeamPlanners:!!location.availableToTeamPlanners};
    if(sublocation)return{name:sublocation.name};
    if(asset)return{name:asset.name,sport:asset.sport||"General",locationIds:asset.locationIds||[],availableToTeamPlanners:!!asset.availableToTeamPlanners};
    if(coach)return{name:coach.name,role:coach.role||"Assistant Coach",inviteEmail:coach.inviteEmail||""};
    if(editingInvite)return{name:editingInvite.name,role:editingInvite.role||"Assistant Coach",inviteEmail:editingInvite.email||""};
    if(editTeamData)return{name:editTeamData.name,sport:editTeamData.sport||"Basketball",colorPrimary:editTeamData.colorPrimary||"",locationIds:editTeamData.locationIds||[]};
    // New org team defaults to (and, in the Sport field below, is restricted
    // to) one of the org's own sports (payload.orgSports, set by
    // TeamsListScreen from the org's own record) rather than whatever sport
    // this coach last touched personally -- Jax's ask. An org with no sports
    // configured yet (empty array) falls back to the old unrestricted behavior.
    const orgSports=modal.type==="addTeam"&&modal.payload&&modal.payload.orgSports;
    const orgDefaultSport=orgSports&&orgSports.length?(orgSports.includes(lastSportRef.current)?lastSportRef.current:orgSports[0]):null;
    return{sport:orgDefaultSport||lastSportRef.current||"Basketball",colorPrimary:nextTeamColor(data.teams)};
  });
  const set=(k,v)=>setF(p=>Object.assign({},p,{[k]:v}));
  const catalogId=activity?activity.sourceCatalogId:(
    isPublicLibraryAdd?((data.catalogs||[]).find(c=>c.sport===(f.sport||"General")&&c.publisherType==="system")||{}).id:null
  );
  const [saving,setSaving]=useState(false);
  const [saveError,setSaveError]=useState("");
  const savingRef=useRef(false);
  // Equipment-add buttons in the drill editor ("From your teams" copy-in and
  // the inline "Add new equipment" field): the createAsset + refreshLibrary
  // round trip is slow enough that a coach taps several times before it
  // responds, and each tap was creating another copy. Same shape as
  // savingRef -- a synchronous ref blocks the burst; teamAddBusyId drives
  // the disabled/"Adding..." UI on the "From your teams" pills.
  const teamAddRef=useRef(false);
  const [teamAddBusyId,setTeamAddBusyId]=useState(null);
  const [addedCoachInfo,setAddedCoachInfo]=useState(null);
  // Packaging Phase C: UX-only pre-checks for the two caps this modal can
  // hit (T1 personal teams, T2 rostered staff). They fail open while plan
  // data loads; the server's cap triggers are the real gate, and a refusal
  // that slips past is mapped to the same catalog notice in save() below.
  const {entitlements:myEnts}=useEntitlements(!!coachId);
  const addTeamPersonal=modal.type==="addTeam"&&!(modal.payload&&modal.payload.organizationId);
  const ownedPersonalTeams=(data.teams||[]).filter(t=>t.ownerUserId===coachId&&!t.organizationId).length;
  const teamAtCap=addTeamPersonal&&!underLimit("teams.personal_count",ownedPersonalTeams,myEnts);
  const coachTeam=modal.type==="addCoach"?(data.teams||[]).find(t=>t.id===modal.payload.teamId):null;
  const {entitlements:coachTeamEnts}=useTeamEntitlements(coachTeam&&!coachTeam.organizationId?coachTeam.id:null);
  const staffCount=coachTeam?coachTeam.coaches.filter(c=>c.userId!==coachTeam.ownerUserId).length+(coachTeam.invites||[]).filter(i=>i.status==="pending").length:0;
  const staffAtCap=!!coachTeam&&!underLimit("teams.assistants",staffCount,coachTeamEnts);
  // New-coach E2E (2026-10-17): the drill cap is checked when the form
  // opens, like the team and staff caps, rather than after the coach has
  // written the whole drill. At any cap the form itself is not shown: just
  // the notice and a Close button, so nothing looks fillable.
  const [drillAtCap,setDrillAtCap]=useState(false);
  useEffect(()=>{
    if(modal.type!=="addActivity"||isPublicLibraryAdd)return;
    let alive=true;
    canCreatePersonalDrill().then(ok=>{if(alive&&ok===false)setDrillAtCap(true);});
    return ()=>{alive=false;};
  },[modal.type,isPublicLibraryAdd]);
  const capBlocked=teamAtCap||staffAtCap||drillAtCap;
  const roleOn=team=>team&&team.ownerUserId===coachId?"head":"assistant";
  const entitlementNotice=(error,team,tokens)=>{
    const id=catalogIdForError(error);
    if(!id)return null;
    const parsed=parseEntitlementError(error)||{};
    return <EntitlementLockedMessage catalogId={id} role={team?roleOn(team):"head"} teamId={team?team.id:null}
      tokens={Object.assign({n:parsed.currentCount,limit:parsed.limit},tokens)} onSecondary={id==="T1"?closeModal:undefined}/>;
  };
  const [staffSuggestions,setStaffSuggestions]=useState([]);
  useEffect(()=>{
    if(modal.type==="addCoach")fetchStaffSuggestions(coachId,modal.payload.teamId).then(setStaffSuggestions);
  },[modal.type]);
  const deleteTeam=async()=>{
    if(deletingTeam)return;
    setDeletingTeam(true);
    await archiveTeam(editTeamData.id);
    await refreshTeams();
    setDeletingTeam(false);
    closeModal();
    navigate("/teams");
  };
  const save=async()=>{
    // useState alone isn't a safe reentrancy guard here: rapid synchronous
    // double-clicks/taps all fire before React re-renders with the updated
    // `saving` value, so they'd all read the same stale `false`. A ref
    // mutates immediately, so the second call sees the block right away.
    if(savingRef.current)return;
    savingRef.current=true;
    setSaving(true);
    setSaveError("");
    try{
    const t=modal.type,p=modal.payload;
    let res=null;
    if(t==="addTeam"){
      if(!f.name)return;
      const teamFields={name:f.name,sport:f.sport||"Basketball",colorPrimary:f.colorPrimary||nextTeamColor(data.teams)};
      const r=(p&&p.organizationId)?await orgCreateTeam(p.organizationId,teamFields):await createTeam(coachId,teamFields);
      if(r&&r.error){setSaveError(entitlementNotice(r.error)||"Couldn't create the team. Try again.");return;}
      await refreshTeams();
    }
    if(t==="editTeam"){if(!f.name)return;await updateTeam(p.team.id,{name:f.name,sport:f.sport||"Basketball",colorPrimary:f.colorPrimary||p.team.colorPrimary});await setTeamLocations(p.team.id,f.locationIds||[]);await refreshTeams();}
    if(t==="addPlayer"){if(!f.firstName)return;res=await createPlayer(p.teamId,{firstName:f.firstName,lastName:f.lastName||"",jersey:f.jersey||"",positions:f.positions||[],bats:f.bats||"",throws:f.throws||"",notes:f.notes||""});if(!res.error)await refreshTeams();}
    if(t==="addCoach"){
      if(!f.name||!f.inviteEmail)return;
      const r=await inviteTeamStaff(p.teamId,{name:f.name,role:f.role||"Assistant Coach",inviteEmail:f.inviteEmail});
      if(r&&r.error){setSaveError(entitlementNotice(r.error,coachTeam)||"Couldn't send the invite. Try again.");return;}
      await refreshTeams();
    }
    if(t==="editCoach"){if(!f.name)return;if(!coach.userId&&!f.inviteEmail)return;await updateStaff(p.coach.id,{name:f.name,role:f.role||"Assistant Coach",inviteEmail:f.inviteEmail||""});await refreshTeams();}
    if(t==="editInvite"){if(!f.name||!f.inviteEmail)return;await editTeamInvite(p.invite.id,{name:f.name,role:f.role||"Assistant Coach",inviteEmail:f.inviteEmail});await refreshTeams();}
    if(t==="addLocation"){
      if(!f.name)return;
      if(p&&p.organizationId)await createOrgLocation(p.organizationId,f.name);
      else await createLocation(coachId,f.name);
      await refreshPlanning();
    }
    if(t==="editLocation"){
      if(!f.name)return;
      await updateLocation(p.location.id,f.name);
      // Org-owned locations are already team-wide visible/usable via
      // can_access_owned -- this toggle (and set_location_team_availability's
      // own RLS) only ever applies to a coach's personal locations.
      if(!p.location.organizationId&&f.availableToTeamPlanners!==!!p.location.availableToTeamPlanners)await setLocationTeamAvailability(p.location.id,f.availableToTeamPlanners);
      await refreshPlanning();
    }
    if(t==="addSublocation"){if(!f.name)return;await createSublocation(p.location.id,f.name);await refreshPlanning();}
    if(t==="editSublocation"){if(!f.name)return;await updateSublocation(p.sublocation.id,f.name);await refreshPlanning();}
    if(t==="addAsset"){if(!f.name)return;await createAsset(coachId,{name:f.name,type:f.assetType||"team",sport:f.assetSport||"General"});await refreshLibrary();}
    if(t==="editAsset"){if(!f.name)return;await updateAsset(p.asset.id,{name:f.name,sport:f.sport||"General"});await setAssetLocations(p.asset.id,f.locationIds||[]);if(!p.asset.organizationId&&p.asset.ownerUserId===coachId&&f.availableToTeamPlanners!==!!p.asset.availableToTeamPlanners)await setAssetTeamAvailability(p.asset.id,f.availableToTeamPlanners);await refreshLibrary();}
    // Real gap found: the equipment/gear inputs are plain uncontrolled text
    // fields read only by their own "Add" button (addInline, above) -- a
    // coach who types a name and then taps Save without ever clicking Add
    // had that text silently discarded, with no equipment actually linked
    // and no indication anything was wrong. Checked here as a real DOM
    // read (these inputs aren't part of `f` state) rather than blocking
    // Add itself, which already works fine on its own.
    if(t==="addActivity"||t==="editActivity"){
      const pendingEquip=document.getElementById("new-equip-inp");
      const pendingGear=document.getElementById("new-gear-inp");
      if((pendingEquip&&pendingEquip.value.trim())||(pendingGear&&pendingGear.value.trim())){
        setSaveError("You typed new equipment but haven't added it yet. Tap Add next to it, or clear the field, before saving.");
        return;
      }
    }
    if(t==="addActivity"){
      if(!f.name)return;
      if(isPublicLibraryAdd&&!catalogId){setSaveError("No public catalog exists for "+(f.sport||"this sport")+" yet.");return;}
      // Personal drills only -- createDrill always saves owner_user_id with
      // no organization_id (create_drill_with_equipment has no org
      // parameter at all), so this cap applies regardless of Coach/Org
      // mode. Checked proactively rather than attempting the insert and
      // parsing whatever generic RLS-violation text comes back, which
      // can't be told apart from any other RLS rejection.
      if(!isPublicLibraryAdd&&!(await canCreatePersonalDrill())){
        setSaveError(<EntitlementLockedMessage catalogId="L2"/>);
        return;
      }
      const payload={
        name:f.name,sport:f.sport||"General",duration:+(f.duration||10),
        description:f.description||"",coachingPoints:f.coachingPoints||"",
        grouping:f.grouping||"whole",numGroups:f.numGroups||2,
        equipment:f.equipment||[],skillTagIds:f.skillTagIds||[],
      };
      res=isPublicLibraryAdd?await createCatalogDrill(catalogId,payload):await createDrill(coachId,payload);
      await refreshLibrary();
    }
    if(t==="editActivity"){
      if(!f.name)return;
      const payload={
        name:f.name,sport:f.sport||"General",duration:+(f.duration||10),
        description:f.description||"",coachingPoints:f.coachingPoints||"",
        grouping:f.grouping||"whole",numGroups:f.numGroups||2,
        equipment:f.equipment||[],skillTagIds:f.skillTagIds||[],
      };
      res=activity.sourceCatalogId?await updateCatalogDrill(p.activity.id,payload):await updateDrill(p.activity.id,payload);
      await refreshLibrary();
    }
    // addActivity/editActivity are the only callers that populate `res`.
    // createDrill/updateDrill now go through an atomic RPC
    // (create_drill_with_equipment / update_drill_with_equipment), so a
    // failure here means nothing at all was written -- no partial drill
    // row, so retrying can't produce a duplicate the way the old
    // insert-then-link path did. Surface the real Postgres/RLS message
    // rather than a canned one.
    if(res&&res.error){setSaveError(entitlementNotice(res.error)||((res.error.message||"Something went wrong")+". Nothing was saved -- adjust and try again."));return;}
    if(t==="addCoach"){setAddedCoachInfo({name:f.name,email:f.inviteEmail});}else{closeModal();}
    }finally{savingRef.current=false;setSaving(false);}
  };
  const TITLES={addTeam:"New Team",editTeam:"Edit Team",addPlayer:"Add Player",addCoach:"Add Coach",editCoach:"Edit Coach",editInvite:"Edit Invite",addLocation:"Add Location",editLocation:"Edit Location",addSublocation:"Add Area",editSublocation:"Edit Area",addAsset:"Add Equipment",editAsset:"Edit Equipment",addActivity:"New Drill",editActivity:"Edit Drill"};
  // Opened from Builder's "+ New Activity": on a big browser this slides in
  // as a right-hand work panel (matching the station "Choose from Library"
  // flow) so the Run of Practice stays visible-but-dimmed on the left,
  // rather than a dialog floating over the seam between the two panes. On a
  // phone, and everywhere else this modal is used, it stays a normal
  // centered/bottom-sheet dialog -- see the .movly-right rules in App.jsx.
  const asRightPanel=(modal.type==="addActivity"||modal.type==="editActivity")&&modal.payload&&modal.payload.fromBuilder;
  return (<div className={"movly"+(asRightPanel?" movly-right":"")} onClick={e=>{if(e.target===e.currentTarget)closeModal();}}>
      <div className="modal">
        <div className="mhandle"/>
        <div className="mtitle">{addedCoachInfo?"Invite Sent":(TITLES[modal.type]||"Add")}</div>
        {sublocationLocation&&<div style={{fontSize:13,color:"var(--text-dim)",marginTop:-8,marginBottom:12}}>for {sublocationLocation.name}</div>}
        {!addedCoachInfo&&teamAtCap&&<div style={{marginBottom:12}}><EntitlementLockedMessage catalogId="T1" role="head" onSecondary={closeModal}/></div>}
        {!addedCoachInfo&&staffAtCap&&<div style={{marginBottom:12}}><EntitlementLockedMessage catalogId="T2" role={roleOn(coachTeam)} teamId={coachTeam.id}/></div>}
        {drillAtCap&&<div style={{marginBottom:12}}><EntitlementLockedMessage catalogId="L2"/></div>}
        {addedCoachInfo&&<div className="fld"><div style={{fontSize:14,lineHeight:1.5}}>{addedCoachInfo.name} will get an email at {addedCoachInfo.email} to accept or decline. You can see the status of this invite on your Coaches screen.</div></div>}
        {sublocationLocation&&(()=>{
          const others=(sublocationLocation.sublocations||[]).filter(s=>!sublocation||s.id!==sublocation.id);
          return (<div className="fld"><label className="lbl">Other areas here</label>
            {others.length===0
              ?<div style={{fontSize:13,color:"var(--text-dim)"}}>None yet -- this is the first.</div>
              :<div style={{display:"flex",flexWrap:"wrap",gap:6}}>{others.map(s=>(<span key={s.id} className="bdg bs">{s.name}</span>))}</div>}
          </div>);
        })()}
        {!addedCoachInfo&&!capBlocked&&modal.type==="addTeam"&&(<div><div className="fld"><label className="lbl">Team Name</label><input className="inp" autoFocus placeholder="e.g. Peoria Eagles 10U" onChange={e=>set("name",e.target.value)}/></div>
          <div className="fld"><label className="lbl">Sport</label><select className="sel" value={f.sport||""} onChange={e=>{set("sport",e.target.value);lastSportRef.current=e.target.value;}}>{(modal.payload&&modal.payload.orgSports&&modal.payload.orgSports.length?modal.payload.orgSports:SPORTS).map(s=><option key={s}>{s}</option>)}</select>{sportNote(f.sport)&&<div style={{fontSize:12,color:"var(--text-dim)",marginTop:4}}>{sportNote(f.sport)}</div>}</div>
          <div className="fld">
            <label className="lbl">Team Color</label>
            <div style={{display:"flex",flexWrap:"wrap",gap:8}}>
              {TEAM_COLORS.map(c=>(<button key={c} type="button" onClick={()=>set("colorPrimary",c)} style={{width:32,height:32,borderRadius:"50%",background:c,border:f.colorPrimary===c?"3px solid var(--ink)":"3px solid transparent",cursor:"pointer",padding:0}}/>))}
            </div>
          </div>
        </div>
        )}
        {modal.type==="addPlayer"&&(<div>
            <div className="g2"><div className="fld"><label className="lbl">First Name</label><input className="inp" autoFocus value={f.firstName||""} onChange={e=>set("firstName",e.target.value)}/></div><div className="fld"><label className="lbl">Last Name</label><input className="inp" value={f.lastName||""} onChange={e=>set("lastName",e.target.value)}/></div></div>
            <div className="fld"><label className="lbl">Jersey #</label><input className="inp" type="number" inputMode="numeric" value={f.jersey||""} onChange={e=>set("jersey",e.target.value)}/></div>
            <PositionPicker sport={playerSport} value={f.positions||[]} onChange={v=>set("positions",v)}/>
            <HandednessPicker sport={playerSport} value={f} onChange={(k,v)=>set(k,v)}/>
            <div className="fld"><label className="lbl">Notes</label><textarea className="ta" value={f.notes||""} onChange={e=>set("notes",e.target.value)}/></div>
          </div>
        )}
        {!addedCoachInfo&&!capBlocked&&modal.type==="addCoach"&&staffSuggestions.length>0&&(
          <div className="fld"><label className="lbl">From your other teams</label>
            <div style={{display:"flex",flexWrap:"wrap",gap:6}}>
              {staffSuggestions.map(s=>(<button key={s.email} type="button" className="btn bxs ghost" onClick={()=>{set("name",s.name);set("inviteEmail",s.email);}}>{s.name}</button>))}
            </div>
          </div>
        )}
        {!addedCoachInfo&&!capBlocked&&(modal.type==="addCoach"||modal.type==="editCoach"||modal.type==="editInvite")&&(<div>
            <div className="fld"><label className="lbl">Name</label><input className="inp" autoFocus value={f.name||""} onChange={e=>set("name",e.target.value)}/></div>
            <div className="fld"><label className="lbl">Role</label>
              <div className="brow">
                {STAFF_ROLES.map(r=>(<button key={r} type="button" className={"btn bsm "+((STAFF_ROLES.includes(f.role)?f.role:"Assistant Coach")===r?"primary":"ghost")} onClick={()=>set("role",r)}>{r}</button>))}
              </div>
            </div>
            {!(coach&&coach.userId)&&<div className="fld"><label className="lbl">Invite Email</label><input className="inp" type="email" placeholder="Needed to send the invite and link their account" value={f.inviteEmail||""} onChange={e=>set("inviteEmail",e.target.value)}/></div>}
          </div>
        )}
        {(modal.type==="addLocation"||modal.type==="editLocation"||modal.type==="addSublocation"||modal.type==="editSublocation")&&(<div className="fld"><label className="lbl">Name</label><input className="inp" autoFocus value={f.name||""} onChange={e=>set("name",e.target.value)}/></div>
        )}
        {/* Delegated Planning spec (Section 4): using this location in one
            shared practice never implies future planning access -- this is
            the separate, explicit opt-in, personal locations only (an
            org-owned location is already team-wide via can_access_owned). */}
        {modal.type==="editLocation"&&!location.organizationId&&(<label className="fld" style={{display:"flex",alignItems:"flex-start",gap:8,cursor:"pointer"}}>
            <input type="checkbox" style={{marginTop:3}} checked={!!f.availableToTeamPlanners} onChange={e=>set("availableToTeamPlanners",e.target.checked)}/>
            <span>
              <div className="lbl" style={{marginBottom:2}}>Available to this team's planners</div>
              <div style={{fontSize:12,color:"var(--text-dim)"}}>Lets a coach you've delegated practice-building to pick this location for future practices, not just see it on a practice you've already scheduled here.</div>
            </span>
          </label>
        )}
        {(modal.type==="addAsset"||modal.type==="editAsset")&&(<div>
            <div className="fld"><label className="lbl">Equipment Name</label><input className="inp" autoFocus value={f.name||""} onChange={e=>set("name",e.target.value)}/></div>
            {modal.type==="editAsset"&&<>
              <div className="fld"><label className="lbl">Sport</label>
                <select className="sel" value={f.sport||"General"} onChange={e=>set("sport",e.target.value)}>
                  {["General","Baseball","Basketball","Football","Soccer","Softball","Lacrosse","Hockey","Volleyball","Tennis","Swimming","Other"].map(s=><option key={s} value={s}>{s}</option>)}
                </select>
              </div>
              <LocationChips locations={(data.locations||[]).filter(l=>asset.organizationId?l.organizationId===asset.organizationId:l.ownerUserId===coachId)} selectedIds={f.locationIds||[]} onToggle={id=>set("locationIds",(f.locationIds||[]).includes(id)?(f.locationIds||[]).filter(x=>x!==id):[...(f.locationIds||[]),id])}/>
              {/* Same explicit opt-in as a location's: seeing this equipment
                  on a practice you share never implies a delegate can pick
                  it for their own planning. Personal equipment only -- org-
                  owned is already team-wide via can_access_asset_owned. */}
              {!asset.organizationId&&asset.ownerUserId===coachId&&(<label className="fld" style={{display:"flex",alignItems:"flex-start",gap:8,cursor:"pointer"}}>
                <input type="checkbox" style={{marginTop:3}} checked={!!f.availableToTeamPlanners} onChange={e=>set("availableToTeamPlanners",e.target.checked)}/>
                <span>
                  <div className="lbl" style={{marginBottom:2}}>Available to your teams' planners</div>
                  <div style={{fontSize:12,color:"var(--text-dim)"}}>Lets a coach you've delegated practice-building to use this equipment when planning, and add it to their own library. Off means it stays yours.</div>
                </span>
              </label>)}
            </>}
          </div>
        )}
        {(modal.type==="editTeam")&&(<div>
            <div className="fld"><label className="lbl">Team Name</label><input className="inp" autoFocus value={f.name||""} onChange={e=>set("name",e.target.value)}/></div>
            <div className="fld"><label className="lbl">Sport</label><select className="sel" value={f.sport||"Basketball"} onChange={e=>set("sport",e.target.value)}>{["General","Baseball","Basketball","Football","Soccer","Softball","Volleyball","Other"].map(s=><option key={s} value={s}>{s}</option>)}</select></div>
            <div className="fld">
              <label className="lbl">Team Color</label>
              <div style={{display:"flex",flexWrap:"wrap",gap:8}}>
                {TEAM_COLORS.map(c=>(<button key={c} type="button" onClick={()=>set("colorPrimary",c)} style={{width:32,height:32,borderRadius:"50%",background:c,border:(f.colorPrimary||editTeamData.colorPrimary)===c?"3px solid var(--ink)":"3px solid transparent",cursor:"pointer",padding:0}}/>))}
              </div>
            </div>
            <LocationChips locations={(data.locations||[]).filter(l=>editTeamData.organizationId?l.organizationId===editTeamData.organizationId:l.ownerUserId===coachId)} selectedIds={f.locationIds||[]} onToggle={id=>set("locationIds",(f.locationIds||[]).includes(id)?(f.locationIds||[]).filter(x=>x!==id):[...(f.locationIds||[]),id])} label="Locations This Team Uses" emptyHint="No restriction set -- every location shows when building a practice for this team." selectedHint="Only the selected location(s) show when building a practice for this team."/>
            {!confirmDeleteTeam&&<button type="button" className="btn ghost bsm bfull" style={{marginTop:14,color:"var(--danger)"}} onClick={()=>setConfirmDeleteTeam(true)}>Delete Team</button>}
            {confirmDeleteTeam&&<div className="confirm-box" style={{marginTop:14}}>
              <div className="confirm-title">Delete team?</div>
              <div className="confirm-body">Permanently removes {editTeamData.name}, its roster and its practices. Cannot be undone.</div>
              <div className="brow"><button type="button" className="btn ghost bsm" onClick={()=>setConfirmDeleteTeam(false)} disabled={deletingTeam}>Cancel</button><button type="button" className="btn danger bsm" onClick={deleteTeam} disabled={deletingTeam}>{deletingTeam?"Deleting...":"Delete"}</button></div>
            </div>}
          </div>
        )}
        {!capBlocked&&(modal.type==="addActivity"||modal.type==="editActivity")&&(<div>
            <div className="fld"><label className="lbl">Name</label><input className="inp" autoFocus={!activity} value={f.name||""} onChange={e=>set("name",e.target.value)}/></div>
            <div className="g2">
              <div className="fld"><label className="lbl">Sport</label><select className="sel" value={f.sport||"General"} onChange={e=>{set("sport",e.target.value);lastSportRef.current=e.target.value;}}>{orderedSports.map(s=><option key={s} value={s}>{s}</option>)}</select></div>
              <div className="fld"><label className="lbl">Default Duration (min)</label><DurStepper value={f.duration||10} min={1} onChange={v=>set("duration",v)}/></div>
            </div>
            <div className="fld"><label className="lbl">Description</label><AutoTextarea minHeight={50} value={f.description||""} onChange={e=>set("description",e.target.value)}/></div>
            <div className="fld"><label className="lbl">Coaching Points</label><AutoTextarea minHeight={50} value={f.coachingPoints||""} onChange={e=>set("coachingPoints",e.target.value)}/></div>
            <div className="fld"><label className="lbl">Player Grouping</label>
              <div style={{display:"flex",gap:6}}>
                {[{v:"whole",l:"Whole Team",sub:"All players together"},{v:"partners",l:"Partners",sub:"Paired in groups of 2"},{v:"groups",l:"Groups",sub:"Split into groups"}].map(({v,l,sub})=>(
                  <button key={v} type="button" className={"seg"+((f.grouping||"whole")===v?" on":"")} style={{lineHeight:1.3}} onClick={()=>set("grouping",v)}>
                    <div>{l}</div>
                    {(f.grouping||"whole")===v&&<div style={{fontSize:10,opacity:.8,marginTop:2}}>{sub}</div>}
                  </button>
                ))}
              </div>
              {(f.grouping||"whole")==="groups"&&<div style={{marginTop:8}}>
                <div style={{fontSize:12,color:"var(--text-dim)",marginBottom:6}}>How many groups?</div>
                <div style={{display:"flex",gap:6}}>
                  {[2,3,4,5,6].map(n=>(<button key={n} type="button" className={"seg"+(f.numGroups===n?" on":"")} style={{fontSize:14}} onClick={()=>set("numGroups",n)}>{n}</button>))}
                </div>
              </div>}
            </div>
            {(()=>{
              const drillSport=f.sport||"General";
              const toggleEquip=id=>{const cur=(f.equipment||[]);const has=cur.includes(id);set("equipment",has?cur.filter(x=>x!==id):[...cur,id]);};
              const addInline=async(inputId,type)=>{
                const el=document.getElementById(inputId);
                if(!el||!el.value.trim())return;
                if(teamAddRef.current)return;
                teamAddRef.current=true;
                const nm=el.value.trim();
                el.value="";
                try{
                  const {data:newAsset}=catalogId
                    ?await createCatalogAsset(catalogId,{name:nm,type,sport:drillSport})
                    :await createAsset(coachId,{name:nm,type,sport:drillSport});
                  if(newAsset)set("equipment",[...(f.equipment||[]),newAsset.id]);
                  await refreshLibrary();
                }finally{teamAddRef.current=false;}
              };
              // The picker only ever offers equipment the drill can actually
              // link: for a catalog drill that's the same catalog's own
              // assets; for a coach's own drill it's strictly the coach's
              // own equipment. It used to filter the whole RLS-visible
              // data.assets by type/sport only -- which, since
              // assets_select_access was widened to expose a teammate's
              // equipment in shared contexts, let a coach select another
              // coach's asset onto a drill in their own library, then hit an
              // RLS rejection on save (activity_library_equipment ->
              // can_link_asset_to_activity). To use a teammate's shared
              // equipment, add it to your own library first (the section
              // below), same "copy, don't reference" rule shared drills use.
              const isCatalog=!!catalogId;
              const poolFor=type=>(data.assets||[]).filter(a=>a.type===type&&(a.sport===drillSport||a.sport==="General")&&(isCatalog?a.sourceCatalogId===catalogId:(a.ownerUserId===coachId&&!a.sourceCatalogId)));
              const teamAssetsPool=poolFor("team");
              const playerAssetsPool=poolFor("player");
              // equipmentPickerAssets, not the bare pool -- a coach can't
              // newly pick equipment they don't own onto a drill (only
              // remove it, or keep whatever's already linked, e.g. from
              // "Add Drill Anyway" on a different drill entirely). See its
              // own comment in ActivityConfigs.jsx.
              const teamAssets=equipmentPickerAssets(teamAssetsPool,f.equipment,data.assets,a=>a.type==="team");
              const playerAssets=equipmentPickerAssets(playerAssetsPool,f.equipment,data.assets,a=>a.type==="player");
              // Equipment a teammate has explicitly shared with their teams'
              // planners (assets.available_to_team_planners) that this coach
              // doesn't already have an equivalent of by name. One tap copies
              // it into the coach's own library (createAsset) and links the
              // new row -- never the teammate's asset id directly.
              const ownedKey=a=>(a.name||"").trim().toLowerCase()+"|"+a.type;
              const ownedKeys=new Set((data.assets||[]).filter(a=>a.ownerUserId===coachId).map(ownedKey));
              const sharedFor=type=>isCatalog?[]:(data.assets||[]).filter(a=>a.type===type&&a.availableToTeamPlanners&&a.ownerUserId&&a.ownerUserId!==coachId&&!a.organizationId&&!a.sourceCatalogId&&(a.sport===drillSport||a.sport==="General")&&!ownedKeys.has(ownedKey(a))&&!(f.equipment||[]).includes(a.id));
              const sharedTeam=sharedFor("team");
              const sharedPlayer=sharedFor("player");
              const addFromTeam=async a=>{
                if(teamAddRef.current)return;
                teamAddRef.current=true;
                setTeamAddBusyId(a.id);
                try{
                  const {data:mine}=await createAsset(coachId,{name:a.name,sport:a.sport,type:a.type});
                  if(mine){set("equipment",[...(f.equipment||[]),mine.id]);await refreshLibrary();}
                }finally{
                  teamAddRef.current=false;
                  setTeamAddBusyId(null);
                }
              };
              const TeamShareRow=({items})=>items.length===0?null:(
                <div style={{marginTop:6}}>
                  <div style={{fontSize:11,color:"var(--text-dim)",marginBottom:4}}>From your teams (adds to your library):</div>
                  <div style={{display:"flex",flexWrap:"wrap",gap:6}}>
                    {items.map(a=>{const busy=teamAddBusyId===a.id;const anyBusy=!!teamAddBusyId;return(
                      <button key={a.id} type="button" disabled={anyBusy} onClick={()=>addFromTeam(a)} style={{padding:"4px 10px",borderRadius:20,border:"1.5px dashed var(--field-accent)",background:"var(--field-tint)",color:"var(--field-accent)",fontSize:13,cursor:anyBusy?"default":"pointer",opacity:anyBusy&&!busy?.5:1}}>{busy?"Adding...":"+ "+a.name}</button>
                    );})}
                  </div>
                </div>
              );
              return(<div>
                <div className="fld"><label className="lbl">Team Equipment</label>
                  <div style={{display:"flex",flexWrap:"wrap",gap:6,marginBottom:6}}>
                    {teamAssets.map(a=>(<EquipmentPickerPill key={a.id} asset={a} selected={(f.equipment||[]).includes(a.id)} onToggle={()=>toggleEquip(a.id)} refreshLibrary={refreshLibrary}/>))}
                    {teamAssets.length===0&&<span style={{fontSize:12,color:"var(--text-dim)"}}>No team equipment in library yet</span>}
                  </div>
                  <div style={{display:"flex",gap:6}}>
                    <input className="inp" placeholder="Add new equipment..." id="new-equip-inp" style={{flex:1}}/>
                    <button type="button" className="btn ghost bxs" onClick={()=>addInline("new-equip-inp","team")}>Add</button>
                  </div>
                  <TeamShareRow items={sharedTeam}/>
                </div>
                <div className="fld"><label className="lbl">Player Gear Needed</label>
                  <div style={{display:"flex",flexWrap:"wrap",gap:6,marginBottom:6}}>
                    {playerAssets.map(a=>(<EquipmentPickerPill key={a.id} asset={a} selected={(f.equipment||[]).includes(a.id)} onToggle={()=>toggleEquip(a.id)} refreshLibrary={refreshLibrary}/>))}
                    {playerAssets.length===0&&<span style={{fontSize:12,color:"var(--text-dim)"}}>No player gear set up for {drillSport} yet</span>}
                  </div>
                  <div style={{display:"flex",gap:6}}>
                    <input className="inp" placeholder="e.g. Batting Helmet" id="new-gear-inp" style={{flex:1}}/>
                    <button type="button" className="btn ghost bxs" onClick={()=>addInline("new-gear-inp","player")}>Add</button>
                  </div>
                  <TeamShareRow items={sharedPlayer}/>
                </div>
              </div>);
            })()}
            <SkillTagPicker data={data} coachId={coachId} sport={f.sport||"General"} selectedIds={f.skillTagIds||[]} onChange={ids=>set("skillTagIds",ids)} refreshLibrary={refreshLibrary} catalogId={catalogId}/>
          </div>
        )}
        {saveError&&!capBlocked&&(typeof saveError==="string"
          ?<div style={{fontSize:13,color:"var(--danger)",marginTop:4}}>{saveError}</div>
          :<div style={{marginTop:4}}>{saveError}</div>)}
        <div className="mfooter">{addedCoachInfo?<button className="btn primary bmd" style={{flex:1}} onClick={closeModal}>Got it</button>:capBlocked?<button className="btn ghost bmd" style={{flex:1}} onClick={closeModal}>Close</button>:(<React.Fragment><button className="btn ghost bmd" onClick={closeModal} disabled={saving}>Cancel</button><button className="btn primary bmd" onClick={save} disabled={saving}>{saving?"Saving...":"Save"}</button></React.Fragment>)}</div>
      </div>
    </div>
  );
}
