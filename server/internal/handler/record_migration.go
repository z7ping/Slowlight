package handler

import (
	"bytes"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"strings"
	"time"

	"gorm.io/gorm"
	"slowlight/internal/model"
)

// Versioned extension of the existing migration snapshot. Keep the legacy
// payload unchanged when this domain is empty. Hidden request fields are
// explicitly serialized for migration only, never exposed by normal APIs.
type migrationOutput struct {
	model.OutputRecord
	RequestID *string `json:"client_request_id"`
	Fingerprint *string `json:"request_fingerprint"`
}
type migrationSummary struct {
	model.SummaryRecord
	RequestID *string `json:"client_request_id"`
	Fingerprint *string `json:"request_fingerprint"`
}
type migrationRecordLink struct {
	model.RecordLink
	Unavailable bool `json:"target_unavailable"`
}
type migrationTagAlias struct {
	SystemTagID uint `json:"system_tag_id"`
	TagID uint `json:"tag_id"`
}
type migrationRecordDomain struct {
	Version int `json:"version"`
	Types []model.RecordType `json:"record_types"`
	Sources []model.RecordSource `json:"record_sources"`
	Outputs []migrationOutput `json:"output_records"`
	Summaries []migrationSummary `json:"summary_records"`
	Keys []model.RecordExternalKey `json:"record_external_keys"`
	OutputTags []model.OutputRecordTag `json:"output_record_tags"`
	SummaryTags []model.SummaryRecordTag `json:"summary_record_tags"`
	Links []migrationRecordLink `json:"record_links"`
	TagAliases []migrationTagAlias `json:"tag_aliases"`
}

func (d *migrationRecordDomain) UnmarshalJSON(data []byte) error {
	type wire migrationRecordDomain
	var v wire
	decoder:=json.NewDecoder(bytes.NewReader(data))
	decoder.DisallowUnknownFields()
	if err:=decoder.Decode(&v);err!=nil{return err}
	if v.Version!=1||v.Types==nil||v.Sources==nil||v.Outputs==nil||v.Summaries==nil||
		v.Keys==nil||v.OutputTags==nil||v.SummaryTags==nil||v.Links==nil||v.TagAliases==nil{return errRecordInput}
	*d=migrationRecordDomain(v)
	return nil
}

func (d *migrationRecordDomain) counts() map[string]int {
	if d==nil{return nil}
	return map[string]int{"record_types":len(d.Types),"record_sources":len(d.Sources),
		"output_records":len(d.Outputs),"summary_records":len(d.Summaries),
		"record_external_keys":len(d.Keys),"output_record_tags":len(d.OutputTags),
		"summary_record_tags":len(d.SummaryTags),"record_links":len(d.Links)}
}

type migrationIdentity struct{kind string;id uint}
type migrationExternalIdentity struct{source uint;id string}
type migrationExternalOwner struct{owner migrationIdentity;deleted bool}

func migrationStampValid(created,updated time.Time)bool{return !created.IsZero()&&!updated.IsZero()}

// Reject incomplete or duplicate graph data before preview or execute. The
// source DB's IDs never become server IDs, even when they happen to match.
func (d *migrationRecordDomain) validate(s MigrationSnapshot)error{
	if d==nil{return nil}
	types:=map[uint]string{}
	typeNames:=map[[2]string]bool{}
	sources:=map[uint]bool{}
	sourceNames:=map[string]bool{}
	for _,row:=range d.Types{
		name,err:=recordName(row.Name)
		_,kindErr:=recordSpecFor(row.Kind)
		_,visualOK:=normalizeRecordTypeVisual(row.Icon,row.Color)
		key:=[2]string{row.Kind,name}
		if err!=nil||kindErr!=nil||!visualOK||row.ID==0||types[row.ID]!=""||typeNames[key]||row.Revision<1||row.SortOrder<0||!migrationStampValid(row.CreatedAt,row.UpdatedAt){return errRecordInput}
		types[row.ID]=row.Kind;typeNames[key]=true
	}
	for _,row:=range d.Sources{
		name,err:=recordName(row.Name)
		if err!=nil||row.ID==0||sources[row.ID]||sourceNames[name]||row.Revision<1||!migrationStampValid(row.CreatedAt,row.UpdatedAt){return errRecordInput}
		sources[row.ID]=true;sourceNames[name]=true
	}
	owners:=map[migrationIdentity]bool{}
	external:=map[migrationExternalIdentity]migrationExternalOwner{}
	requests:=map[[2]string]bool{}
	check:=func(kind string,id,typeID uint,sourceID *uint,externalID,requestID,fingerprint *string,localRevision,sourceRevision int,created,updated time.Time,deleted bool,draft recordDraft)error{
		key:=migrationIdentity{kind,id}
		if id==0||owners[key]||types[typeID]!=kind||localRevision<1||!migrationStampValid(created,updated){return errRecordInput}
		canonical,err:=validateRecordDraftFields(kind,draft,time.Time{},time.UTC,false)
		if err!=nil{return err}
		if canonical.Title!=draft.Title{return errRecordInput}
		if (sourceID==nil)!=(externalID==nil){return errRecordInput}
		if sourceID!=nil{
			if !sources[*sourceID]||sourceRevision<1||*externalID==""||strings.TrimSpace(*externalID)!=*externalID||!recordText(*externalID,200){return errRecordInput}
			e:=migrationExternalIdentity{*sourceID,*externalID}
			if _,ok:=external[e];ok{return errRecordConflict}
			external[e]=migrationExternalOwner{key,deleted}
		}else if sourceRevision!=0{return errRecordInput}
		if requestID!=nil{
			if *requestID==""||strings.TrimSpace(*requestID)!=*requestID||!recordText(*requestID,100){return errRecordInput}
			r:=[2]string{kind,*requestID};if requests[r]{return errRecordConflict};requests[r]=true
		}
		if fingerprint!=nil{
			if requestID==nil||len(*fingerprint)!=67||(!strings.HasPrefix(*fingerprint,"v1:")&&!strings.HasPrefix(*fingerprint,"m1:")){return errRecordInput}
			if _,err:=hex.DecodeString((*fingerprint)[3:]);err!=nil{return errRecordInput}
		}
		owners[key]=true;return nil
	}
	for _,row:=range d.Outputs{
		draft:=recordDraft{TypeID:row.TypeID,Title:row.Title,Description:row.Description,OccurredAt:row.OccurredAt,OccurredDate:row.OccurredDate,SourceURL:row.SourceURL,LocalNote:row.LocalNote}
		if err:=check(model.RecordKindOutput,row.ID,row.TypeID,row.SourceID,row.ExternalID,row.RequestID,row.Fingerprint,row.LocalRevision,row.SourceRevision,row.CreatedAt,row.UpdatedAt,row.DeletedAt.Valid,draft);err!=nil{return err}
	}
	for _,row:=range d.Summaries{
		if row.RecordedAt.IsZero(){return errRecordInput}
		draft:=recordDraft{TypeID:row.TypeID,Title:row.Title,ContentMarkdown:row.ContentMarkdown,PeriodStart:row.PeriodStart,PeriodEnd:row.PeriodEnd,SourceURL:row.SourceURL,LocalNote:row.LocalNote}
		if err:=check(model.RecordKindSummary,row.ID,row.TypeID,row.SourceID,row.ExternalID,row.RequestID,row.Fingerprint,row.LocalRevision,row.SourceRevision,row.CreatedAt,row.UpdatedAt,row.DeletedAt.Valid,draft);err!=nil{return err}
	}
	seenKeys:=map[migrationExternalIdentity]bool{}
	for _,row:=range d.Keys{
		key:=migrationExternalIdentity{row.SourceID,row.ExternalID}
		owner,ok:=external[key]
		if !ok||seenKeys[key]||owner.owner!=(migrationIdentity{row.Kind,row.RecordID})||owner.deleted!=row.DeletedAt.Valid||!migrationStampValid(row.CreatedAt,row.UpdatedAt){return errRecordInput}
		seenKeys[key]=true
	}
	if len(seenKeys)!=len(external){return errRecordInput}
	tags:=map[uint]bool{}
	for _,row:=range s.Tags{tags[row.LocalID]=true}
	systemTags:=map[uint]bool{}
	for _,row:=range s.SystemTags{systemTags[row.LocalID]=true}
	aliases:=map[uint]bool{}
	for _,alias:=range d.TagAliases{
		if alias.SystemTagID==0||alias.TagID==0||!systemTags[alias.SystemTagID]||!tags[alias.TagID]||aliases[alias.SystemTagID]{return errRecordInput}
		aliases[alias.SystemTagID]=true
	}
	tagLinks:=map[struct{owner migrationIdentity;tag uint}]bool{}
	tagCounts:=map[migrationIdentity]int{}
	checkTag:=func(kind string,id,tag uint)error{
		owner:=migrationIdentity{kind,id}
		key:=struct{owner migrationIdentity;tag uint}{owner,tag}
		if !owners[owner]||tag==0||!tags[tag]||tagLinks[key]||tagCounts[owner]>=64{return errRecordInput}
		tagLinks[key]=true;tagCounts[owner]++;return nil
	}
	for _,row:=range d.OutputTags{if err:=checkTag(model.RecordKindOutput,row.RecordID,row.TagID);err!=nil{return err}}
	for _,row:=range d.SummaryTags{if err:=checkTag(model.RecordKindSummary,row.RecordID,row.TagID);err!=nil{return err}}
	targets:=map[migrationIdentity]bool{}
	for _,row:=range s.Tasks{targets[migrationIdentity{"task",row.LocalID}]=true}
	for _,row:=range s.Habits{targets[migrationIdentity{"habit",row.LocalID}]=true}
	for _,row:=range s.Sessions{targets[migrationIdentity{"session",row.LocalID}]=true}
	links:=map[[2]migrationIdentity]bool{}
	linkCounts:=map[migrationIdentity]int{}
	for _,row:=range d.Links{
		owner,target:=migrationIdentity{row.RecordKind,row.RecordID},migrationIdentity{row.TargetKind,row.TargetID}
		key:=[2]migrationIdentity{owner,target}
		_,err:=recordTargetSpec(row.TargetKind)
		if !owners[owner]||err!=nil||row.TargetID==0||row.CreatedAt.IsZero()||links[key]||linkCounts[owner]>=maxRecordLinks||row.Unavailable==targets[target]{return errRecordInput}
		links[key]=true;linkCounts[owner]++
	}
	return nil
}

func recordMigrationConflictQuery(db *gorm.DB,userID uint,table,kind,name string)*gorm.DB{
	q:=db.Table(table).Where("user_id = ? AND name = ?",userID,name)
	if kind!=""{q=q.Where("kind = ?",kind)}
	return q
}

func collectRecordMigrationConflicts(db *gorm.DB,userID uint,d *migrationRecordDomain)([]MigrationConflict,error){
	conflicts:=[]MigrationConflict{}
	if d==nil{return conflicts,nil}
	lookup:=func(table,entity,kind string,id uint,raw string)error{
		name,err:=recordName(raw);if err!=nil{return err}
		var row struct{ID uint;Revision int;UpdatedAt time.Time}
		if err:=recordMigrationConflictQuery(db,userID,table,kind,name).Select("id, revision, updated_at").Limit(1).Scan(&row).Error;err!=nil{return err}
		if row.ID!=0{conflicts=append(conflicts,MigrationConflict{Entity:entity,LocalID:id,Name:name,Reason:"云端存在同名配置",RemoteID:row.ID,RemoteVersion:fmt.Sprintf("%d:%s",row.Revision,row.UpdatedAt.UTC().Format(time.RFC3339Nano))})}
		return nil
	}
	for _,row:=range d.Types{if err:=lookup("record_types","record_type",row.Kind,row.ID,row.Name);err!=nil{return nil,err}}
	for _,row:=range d.Sources{if err:=lookup("record_sources","record_source","",row.ID,row.Name);err!=nil{return nil,err}}
	return conflicts,nil
}

// Reuse the existing cloud/local/both policy. Renaming a cloud config keeps
// its identity and advances its revision; suffixes fit the actual 50-rune limit.
func resolveRecordMigrationConfig(tx *gorm.DB,userID uint,table,kind,raw,policy string)(string,uint,error){
	name,err:=recordName(raw);if err!=nil{return "",0,err}
	q:=func(value string)*gorm.DB{return recordMigrationConflictQuery(tx,userID,table,kind,value)}
	var existing struct{ID uint}
	if err:=q(name).Select("id").Limit(1).Scan(&existing).Error;err!=nil{return "",0,err}
	if existing.ID==0{return name,0,nil}
	if policy=="cloud"{return name,existing.ID,nil}
	if policy!="both"&&policy!="local"{return "",0,errRecordConflict}
	for i:=1;i<=10000;i++{
		suffix:=fmt.Sprintf("（本地副本 %d）",i)
		if policy=="local"{suffix=fmt.Sprintf("（云端备份 %d）",i)}
		runes:=[]rune(name)
		limit:=50-len([]rune(suffix))
		if len(runes)>limit{runes=runes[:limit]}
		candidate:=string(runes)+suffix
		var count int64
		if err:=q(candidate).Count(&count).Error;err!=nil{return "",0,err}
		if count!=0{continue}
		if policy=="both"{return candidate,0,nil}
		change:=q(name).Where("id = ?",existing.ID).Updates(map[string]interface{}{"name":candidate,"revision":gorm.Expr("revision + 1"),"updated_at":time.Now().UTC()})
		if change.Error!=nil{return "",0,change.Error};if change.RowsAffected!=1{return "",0,errRecordConflict}
		return name,0,nil
	}
	return "",0,errRecordConflict
}

// The original request digest uses local ID namespaces. Mark the imported
// digest as migration-origin rather than claiming it is a cloud v1 digest.
// Manual replay then returns conflict/read-by-request, never a duplicate.
func migratedFingerprint(value *string)*string{
	if value==nil{return nil}
	v:="m1:"+(*value)[3:]
	return &v
}

func importRecordMigration(tx *gorm.DB,userID uint,d *migrationRecordDomain,policies map[string]string,legacy map[string]map[uint]uint)(map[string]interface{},error){
	ids:=map[string]interface{}{}
	if d==nil{return ids,nil}
	// Preserve the two tag ID namespaces. A cloud conflict choice cannot
	// silently replace an existing managed label's canonical identity.
	for _,alias:=range d.TagAliases{
		systemID,tagID:=legacy["system_tag"][alias.SystemTagID],legacy["tag"][alias.TagID]
		if systemID==0||tagID==0{return nil,errRecordInput}
		var prior model.LegacySystemTagAlias
		err:=tx.Where("user_id = ? AND system_tag_id = ?",userID,systemID).Limit(1).Find(&prior).Error
		if err!=nil{return nil,err}
		if prior.SystemTagID!=0{
			if prior.TagID!=tagID{return nil,errRecordConflict}
		}else if err:=tx.Create(&model.LegacySystemTagAlias{UserID:userID,SystemTagID:systemID,TagID:tagID}).Error;err!=nil{return nil,err}
	}
	typeIDs,sourceIDs,outIDs,sumIDs:=map[uint]uint{},map[uint]uint{},map[uint]uint{},map[uint]uint{}
	for _,row:=range d.Types{
		local:=row.ID
		name,remote,err:=resolveRecordMigrationConfig(tx,userID,"record_types",row.Kind,row.Name,policies[migrationConflictKey("record_type",local)])
		if err!=nil{return nil,err}
		if remote==0{
			row.ID=0;row.UserID=userID;row.Name=name;row.Color,_=normalizeRecordTypeVisual(row.Icon,row.Color)
			if err:=tx.Create(&row).Error;err!=nil{return nil,err};remote=row.ID
		}
		typeIDs[local]=remote
	}
	for _,row:=range d.Sources{
		local:=row.ID
		name,remote,err:=resolveRecordMigrationConfig(tx,userID,"record_sources","",row.Name,policies[migrationConflictKey("record_source",local)])
		if err!=nil{return nil,err}
		if remote==0{
			row.ID=0;row.UserID=userID;row.Name=name
			if err:=tx.Create(&row).Error;err!=nil{return nil,err};remote=row.ID
		}
		sourceIDs[local]=remote
	}
	mapSource:=func(id *uint)(*uint,error){
		if id==nil{return nil,nil}
		mapped:=sourceIDs[*id];if mapped==0{return nil,errRecordInput};return &mapped,nil
	}
	// Existing source-key tombstones and manual request identities are not
	// overwritten by an import from another local database.
	checkIdentity:=func(kind string,source *uint,external,request *string)error{
		spec,_:=recordSpecFor(kind)
		var count int64
		if request!=nil{
			if err:=tx.Table(spec.table).Where("user_id = ? AND client_request_id = ?",userID,*request).Count(&count).Error;err!=nil{return err}
			if count!=0{return errRecordConflict}
		}
		if source!=nil{
			if err:=rejectActionIdentityForRecord(tx,userID,*source,*external);err!=nil{return err}
			if err:=tx.Table("record_external_keys").Where("user_id = ? AND source_id = ? AND external_id = ?",userID,*source,*external).Count(&count).Error;err!=nil{return err}
			if count!=0{return errRecordConflict}
		}
		return nil
	}
	for _,item:=range d.Outputs{
		row:=item.OutputRecord;local:=row.ID
		row.ID=0;row.UserID=userID;row.TypeID=typeIDs[row.TypeID]
		var err error
		row.SourceID,err=mapSource(row.SourceID);if err!=nil{return nil,err}
		row.ClientRequestID=item.RequestID;row.RequestFingerprint=migratedFingerprint(item.Fingerprint)
		if row.TypeID==0{return nil,errRecordInput}
		if err:=checkIdentity(model.RecordKindOutput,row.SourceID,row.ExternalID,row.ClientRequestID);err!=nil{return nil,err}
		if err:=tx.Create(&row).Error;err!=nil{return nil,err}
		outIDs[local]=row.ID
		if err:=syncOutputFact(tx,userID,row.ID,row.OccurredAt,row.DeletedAt.Valid);err!=nil{return nil,err}
	}
	for _,item:=range d.Summaries{
		row:=item.SummaryRecord;local:=row.ID
		row.ID=0;row.UserID=userID;row.TypeID=typeIDs[row.TypeID]
		var err error
		row.SourceID,err=mapSource(row.SourceID);if err!=nil{return nil,err}
		row.ClientRequestID=item.RequestID;row.RequestFingerprint=migratedFingerprint(item.Fingerprint)
		if row.TypeID==0{return nil,errRecordInput}
		if err:=checkIdentity(model.RecordKindSummary,row.SourceID,row.ExternalID,row.ClientRequestID);err!=nil{return nil,err}
		if err:=tx.Create(&row).Error;err!=nil{return nil,err}
		sumIDs[local]=row.ID
	}
	recordID:=func(kind string,id uint)uint{
		if kind==model.RecordKindOutput{return outIDs[id]}
		if kind==model.RecordKindSummary{return sumIDs[id]}
		return 0
	}
	for _,row:=range d.Keys{
		row.UserID=userID;row.SourceID=sourceIDs[row.SourceID];row.RecordID=recordID(row.Kind,row.RecordID)
		if row.SourceID==0||row.RecordID==0{return nil,errRecordInput}
		if err:=rejectActionIdentityForRecord(tx,userID,row.SourceID,row.ExternalID);err!=nil{return nil,err}
		var count int64
		if err:=tx.Table("record_external_keys").Where("user_id = ? AND source_id = ? AND external_id = ?",userID,row.SourceID,row.ExternalID).Count(&count).Error;err!=nil{return nil,err}
		if count!=0{return nil,errRecordConflict}
		if err:=tx.Create(&row).Error;err!=nil{return nil,err}
	}
	for _,row:=range d.OutputTags{
		row.RecordID=outIDs[row.RecordID];row.TagID=legacy["tag"][row.TagID]
		if row.RecordID==0||row.TagID==0{return nil,errRecordInput}
		if err:=tx.Create(&row).Error;err!=nil{return nil,err}
	}
	for _,row:=range d.SummaryTags{
		row.RecordID=sumIDs[row.RecordID];row.TagID=legacy["tag"][row.TagID]
		if row.RecordID==0||row.TagID==0{return nil,errRecordInput}
		if err:=tx.Create(&row).Error;err!=nil{return nil,err}
	}
	unavailable:=map[string]uint{}
	for _,item:=range d.Links{
		row:=item.RecordLink;row.UserID=userID;row.RecordID=recordID(row.RecordKind,row.RecordID)
		if row.RecordID==0{return nil,errRecordInput}
		localTarget:=row.TargetID
		if item.Unavailable{
			// Reserve a never-assigned server ID without fabricating a task,
			// habit or session. Persist the mapping in the durable receipt.
			key:=migrationConflictKey(row.TargetKind,localTarget)
			target:=unavailable[key]
			if target==0{
				spec,err:=recordTargetSpec(row.TargetKind);if err!=nil{return nil,err}
				if tx.Dialector.Name()!="postgres"{return nil,errRecordInput}
				for attempts:=0;attempts<100;attempts++{
					if err:=tx.Raw("SELECT nextval(pg_get_serial_sequence(?, 'id'))",spec.table).Scan(&target).Error;err!=nil{return nil,err}
					var rows,links int64
					if err:=tx.Table(spec.table).Where("id = ?",target).Count(&rows).Error;err!=nil{return nil,err}
					if err:=tx.Table("record_links").Where("target_kind = ? AND target_id = ?",row.TargetKind,target).Count(&links).Error;err!=nil{return nil,err}
					if target!=0&&rows==0&&links==0{break}
					target=0
				}
				if target==0{return nil,errRecordConflict};unavailable[key]=target
			}
			row.TargetID=target
		}else{row.TargetID=legacy[row.TargetKind][localTarget]}
		if row.TargetID==0{return nil,errRecordInput}
		if err:=tx.Create(&row).Error;err!=nil{return nil,err}
	}
	ids["record_types"]=typeIDs;ids["record_sources"]=sourceIDs;ids["output_records"]=outIDs;ids["summary_records"]=sumIDs;ids["unavailable_targets"]=unavailable
	aliasIDs:=map[uint]uint{}
	for _,alias:=range d.TagAliases{aliasIDs[alias.SystemTagID]=legacy["tag"][alias.TagID]}
	ids["tag_aliases"]=aliasIDs
	return ids,nil
}
