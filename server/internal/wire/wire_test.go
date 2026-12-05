package wire

import (
	"reflect"
	"strings"
	"testing"

	"google.golang.org/protobuf/encoding/protowire"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/reflect/protoreflect"
	"google.golang.org/protobuf/reflect/protoregistry"
)

func roundTrip[T proto.Message](t *testing.T, name string, in T, out T) {
	t.Helper()
	b, err := proto.Marshal(in)
	if err != nil {
		t.Fatalf("%s: marshal: %v", name, err)
	}
	if err := proto.Unmarshal(b, out); err != nil {
		t.Fatalf("%s: unmarshal: %v", name, err)
	}
	if !proto.Equal(in, out) {
		t.Fatalf("%s: round trip changed the message:\n in  %v\n out %v", name, in, out)
	}
}

func TestClientFrameRoundTrip(t *testing.T) {
	for name, f := range map[string]*ClientFrame{
		"hello": {Body: &ClientFrame_Hello{Hello: &Hello{AccessToken: "tok", Protocol: 1, AppVersion: "1.0"}}},
		"location": {Body: &ClientFrame_Location{Location: &LocationUpdate{Seq: 7, LatE7: -337_000_000, LngE7: 1_512_093_000,
			HeadingDeg: 359, SpeedCms: 2_500, AccuracyM: 5, ClientMs: 1_700_000_000_000}}},
		"location extremes": {Body: &ClientFrame_Location{Location: &LocationUpdate{LatE7: -900_000_000, LngE7: 1_800_000_000, HeadingDeg: 360}}},
		"viewport":          {Body: &ClientFrame_Viewport{Viewport: &SetViewport{MinLatE7: -1, MinLngE7: -2, MaxLatE7: 3, MaxLngE7: 4}}},
		"ping":              {Body: &ClientFrame_Ping{Ping: &Ping{ClientMs: 42}}},
		"join":              {Body: &ClientFrame_JoinConvoy{JoinConvoy: &JoinConvoy{ConvoyId: "c1"}}},
		"leave":             {Body: &ClientFrame_LeaveConvoy{LeaveConvoy: &LeaveConvoy{}}},
		"refresh":           {Body: &ClientFrame_RefreshToken{RefreshToken: &RefreshToken{AccessToken: "t2"}}},
		"zones": {Body: &ClientFrame_HomeZones{HomeZones: &SetHomeZones{Zones: []*Zone{
			{LatE7: 1, LngE7: 2, RadiusM: 300}, {LatE7: -1, LngE7: -2, RadiusM: 300}}}}},
		"empty": {},
	} {
		roundTrip(t, name, f, &ClientFrame{})
	}
}

func TestServerFrameRoundTrip(t *testing.T) {
	info := &EntityInfo{Relation: Relation_FRIEND, MarkerIcon: "coupe", MarkerTrail: "t", PaintRgb: 0xFFAA00,
		DisplayName: "Ana", CarLabel: "E30"}
	for name, f := range map[string]*ServerFrame{
		"welcome": {Body: &ServerFrame_Welcome{Welcome: &Welcome{Uid: 9, ServerMs: 10, TickMs: 100, Node: "n1"}}},
		"batch": {Body: &ServerFrame_Batch{Batch: &Batch{ServerMs: 5,
			Updates: []*EntityUpdate{
				{Uid: 1, LatE7: 2, LngE7: 3, HeadingDeg: 90, Tier: Tier_PRECISE, AgeDs: 4, OriginMs: 5, Info: info},
				{Uid: 2, LatE7: -2, LngE7: -3, HeadingDeg: 360, Tier: Tier_APPROX},
			},
			Gone:       []uint64{3, 4},
			Aggregates: []*CellAggregate{{H3: 0x87283472bffffff, Count: 12}}}}},
		"pong":  {Body: &ServerFrame_Pong{Pong: &Pong{ClientMs: 1, ServerMs: 2}}},
		"error": {Body: &ServerFrame_Error{Error: &Error{Code: Error_SLOW_CONSUMER, Message: "slow"}}},
		"convoy": {Body: &ServerFrame_Convoy{Convoy: &ConvoyState{ConvoyId: "c", LeaderUid: 1, MemberUids: []uint64{1, 2},
			Destination: &Destination{LatE7: 1, LngE7: 2, Name: "Pub"}, RoutePolyline: []byte("_p~iF~ps|U"),
			Regroup: &Regroup{LatE7: 3, LngE7: 4, SetMs: 5}, Ended: true}}},
		"map event": {Body: &ServerFrame_MapEvent{MapEvent: &MapEvent{Kind: MapEvent_MEET, Id: "m", Op: MapEvent_UPSERT,
			LatE7: 1, LngE7: 2, Subtype: "cruise", Title: "Sunday"}}},
	} {
		roundTrip(t, name, f, &ServerFrame{})
	}
}

// The info field is optional: absent and empty must stay distinguishable, so
// a client can tell "no change" from "cleared".
func TestOptionalInfoPresence(t *testing.T) {
	for _, u := range []*EntityUpdate{{Uid: 1}, {Uid: 1, Info: &EntityInfo{}}} {
		out := &EntityUpdate{}
		roundTrip(t, "info presence", u, out)
		if (u.Info == nil) != (out.Info == nil) {
			t.Fatalf("info presence lost: in %v out %v", u.Info, out.Info)
		}
	}
}

func TestMalformedFramesRejected(t *testing.T) {
	valid, _ := proto.Marshal(&ClientFrame{Body: &ClientFrame_Hello{Hello: &Hello{AccessToken: "tok"}}})
	for name, b := range map[string][]byte{
		"truncated":               valid[:len(valid)-1],
		"field number zero":       {0x00, 0x01},
		"truncated varint":        {0x08, 0x80},
		"length beyond buffer":    {0x0a, 0x7f, 0x00},
		"bad wire type":           {0x0f},
		"end group without start": {0x0c},
		"invalid utf-8 string":    protowire.AppendString(protowire.AppendTag(nil, 1, protowire.BytesType), string([]byte{0x0a, 0x02, 0xff, 0xfe})),
	} {
		if err := proto.Unmarshal(b, &ClientFrame{}); err == nil {
			t.Errorf("%s: %x decoded without error", name, b)
		}
	}
	// Unknown fields, and known fields with the wrong wire type, are kept as
	// unknown bytes (proto3 forward compatibility) and never land in the body.
	for name, b := range map[string][]byte{
		"unknown field":                protowire.AppendVarint(protowire.AppendTag(nil, 99, protowire.VarintType), 1),
		"wrong wire type for location": protowire.AppendVarint(protowire.AppendTag(nil, 2, protowire.VarintType), 1),
	} {
		f := &ClientFrame{}
		if err := proto.Unmarshal(b, f); err != nil || f.Body != nil {
			t.Errorf("%s: err=%v body=%v", name, err, f.Body)
		}
	}
}

// Field numbers are normative (PLAN section 6): pin every one.
func TestFieldNumbersMatchPlan(t *testing.T) {
	want := map[string]string{
		"ClientFrame":    "hello=1 location=2 viewport=3 ping=4 join_convoy=5 leave_convoy=6 refresh_token=7 home_zones=8",
		"Hello":          "access_token=1 protocol=2 app_version=3",
		"LocationUpdate": "seq=1 lat_e7=2 lng_e7=3 heading_deg=4 speed_cms=5 accuracy_m=6 client_ms=7",
		"SetViewport":    "min_lat_e7=1 min_lng_e7=2 max_lat_e7=3 max_lng_e7=4",
		"Ping":           "client_ms=1",
		"JoinConvoy":     "convoy_id=1",
		"LeaveConvoy":    "",
		"RefreshToken":   "access_token=1",
		"SetHomeZones":   "zones=1",
		"Zone":           "lat_e7=1 lng_e7=2 radius_m=3",
		"ServerFrame":    "welcome=1 batch=2 pong=3 error=4 convoy=5 map_event=6",
		"Welcome":        "uid=1 server_ms=2 tick_ms=3 node=4",
		"Batch":          "server_ms=1 updates=2 gone=3 aggregates=4",
		"EntityUpdate":   "uid=1 lat_e7=2 lng_e7=3 heading_deg=4 tier=5 age_ds=6 origin_ms=7 info=8",
		"EntityInfo":     "relation=1 marker_icon=2 marker_trail=3 paint_rgb=4 display_name=5 car_label=6",
		"CellAggregate":  "h3=1 count=2",
		"Pong":           "client_ms=1 server_ms=2",
		"Error":          "code=1 message=2",
		"ConvoyState":    "convoy_id=1 leader_uid=2 member_uids=3 destination=4 route_polyline=5 regroup=6 ended=7",
		"Destination":    "lat_e7=1 lng_e7=2 name=3",
		"Regroup":        "lat_e7=1 lng_e7=2 set_ms=3",
		"MapEvent":       "kind=1 id=2 op=3 lat_e7=4 lng_e7=5 subtype=6 title=7",
	}
	msgs := File_waypoints_v1_realtime_proto.Messages()
	if msgs.Len() != len(want) {
		t.Errorf("%d messages in the schema, %d pinned", msgs.Len(), len(want))
	}
	for i := 0; i < msgs.Len(); i++ {
		m := msgs.Get(i)
		w, ok := want[string(m.Name())]
		if !ok {
			t.Errorf("message %s is not pinned", m.Name())
			continue
		}
		var got []string
		for j := 0; j < m.Fields().Len(); j++ {
			f := m.Fields().Get(j)
			got = append(got, string(f.Name())+"="+itoa(int(f.Number())))
		}
		if strings.Join(got, " ") != w {
			t.Errorf("%s fields = %q, want %q", m.Name(), strings.Join(got, " "), w)
		}
	}
	for _, m := range []protoreflect.MessageDescriptor{
		(&LocationUpdate{}).ProtoReflect().Descriptor(), (&EntityUpdate{}).ProtoReflect().Descriptor(),
	} {
		for _, n := range []protoreflect.Name{"lat_e7", "lng_e7"} {
			if k := m.Fields().ByName(n).Kind(); k != protoreflect.Sfixed32Kind {
				t.Errorf("%s.%s is %v, want sfixed32", m.Name(), n, k)
			}
		}
	}
}

func itoa(n int) string {
	if n < 10 {
		return string(rune('0' + n))
	}
	return itoa(n/10) + string(rune('0'+n%10))
}

// PRD 2.1 rule 6: no message the server sends to a viewer has a field that
// could carry speed. Walk everything reachable from ServerFrame.
func TestNoSpeedReachableFromServerFrame(t *testing.T) {
	seen := map[protoreflect.FullName]bool{}
	var walk func(m protoreflect.MessageDescriptor)
	walk = func(m protoreflect.MessageDescriptor) {
		if seen[m.FullName()] {
			return
		}
		seen[m.FullName()] = true
		for i := 0; i < m.Fields().Len(); i++ {
			f := m.Fields().Get(i)
			if strings.Contains(strings.ToLower(string(f.Name())), "speed") ||
				strings.Contains(strings.ToLower(string(f.Name())), "velocity") {
				t.Errorf("%s.%s can carry speed to a viewer", m.Name(), f.Name())
			}
			if f.Message() != nil {
				walk(f.Message())
			}
		}
	}
	walk((&ServerFrame{}).ProtoReflect().Descriptor())
	if !seen["waypoints.v1.EntityUpdate"] {
		t.Fatal("walk did not reach EntityUpdate")
	}
}

// The precise EntityUpdate stays near the plan's 22 bytes without info.
func TestEntityUpdateSize(t *testing.T) {
	u := &EntityUpdate{Uid: 123_456, LatE7: 515_074_000, LngE7: -1_278_000, HeadingDeg: 270, Tier: Tier_PRECISE, AgeDs: 12}
	if n := proto.Size(u); n > 24 {
		t.Errorf("EntityUpdate is %d bytes, plan budget is about 22", n)
	}
}

func TestEnums(t *testing.T) {
	for _, tc := range []struct {
		e    protoreflect.Enum
		name string
	}{
		{Tier_PRECISE, "PRECISE"}, {Tier_APPROX, "APPROX"}, {Tier_TIER_UNSPECIFIED, "TIER_UNSPECIFIED"},
		{Relation_NEARBY, "NEARBY"}, {Relation_CONVOY, "CONVOY"},
		{Error_BAD_FRAME, "BAD_FRAME"}, {Error_SHUTTING_DOWN, "SHUTTING_DOWN"},
		{MapEvent_HELP, "HELP"}, {MapEvent_REMOVE, "REMOVE"},
	} {
		if got := tc.e.(interface{ String() string }).String(); got != tc.name {
			t.Errorf("String() = %q, want %q", got, tc.name)
		}
		if tc.e.Descriptor().Values().ByNumber(tc.e.Number()).Name() != protoreflect.Name(tc.name) {
			t.Errorf("%s: descriptor mismatch", tc.name)
		}
	}
	if Tier(99).String() != "99" {
		t.Errorf("unknown enum value prints %q", Tier(99).String())
	}
}

// Exercise every generated accessor on nil and populated values so a broken
// regeneration (a getter that dereferences nil, a missing oneof case) fails here.
func TestGeneratedAccessors(t *testing.T) {
	var enumCount, msgCount int
	protoregistry.GlobalTypes.RangeEnums(func(et protoreflect.EnumType) bool {
		if et.Descriptor().ParentFile() != File_waypoints_v1_realtime_proto {
			return true
		}
		enumCount++
		e := et.New(1)
		callAll(t, reflect.ValueOf(e))
		v := reflect.New(reflect.TypeOf(e))
		v.Elem().Set(reflect.ValueOf(e))
		if m := v.MethodByName("UnmarshalJSON"); m.IsValid() {
			m.Call([]reflect.Value{reflect.ValueOf([]byte("1"))})
		}
		return true
	})
	protoregistry.GlobalTypes.RangeMessages(func(mt protoreflect.MessageType) bool {
		if mt.Descriptor().ParentFile() != File_waypoints_v1_realtime_proto {
			return true
		}
		msgCount++
		m := mt.New().Interface()
		callAll(t, reflect.Zero(reflect.TypeOf(m))) // nil receiver
		populate(m.ProtoReflect())
		callAll(t, reflect.ValueOf(m))
		return true
	})
	if enumCount != 5 || msgCount != 22 {
		t.Errorf("found %d enums and %d messages, want 5 and 22", enumCount, msgCount)
	}
	// Each oneof getter returns its own body and nil for the others.
	clientBodies := []isClientFrame_Body{
		&ClientFrame_Hello{Hello: &Hello{}}, &ClientFrame_Location{Location: &LocationUpdate{}},
		&ClientFrame_Viewport{Viewport: &SetViewport{}}, &ClientFrame_Ping{Ping: &Ping{}},
		&ClientFrame_JoinConvoy{JoinConvoy: &JoinConvoy{}}, &ClientFrame_LeaveConvoy{LeaveConvoy: &LeaveConvoy{}},
		&ClientFrame_RefreshToken{RefreshToken: &RefreshToken{}}, &ClientFrame_HomeZones{HomeZones: &SetHomeZones{}},
	}
	for _, b := range clientBodies {
		b.isClientFrame_Body()
		f := &ClientFrame{Body: b}
		if f.GetBody() != b {
			t.Errorf("GetBody lost %T", b)
		}
		set := 0
		for _, got := range []bool{f.GetHello() != nil, f.GetLocation() != nil, f.GetViewport() != nil, f.GetPing() != nil,
			f.GetJoinConvoy() != nil, f.GetLeaveConvoy() != nil, f.GetRefreshToken() != nil, f.GetHomeZones() != nil} {
			if got {
				set++
			}
		}
		if set != 1 {
			t.Errorf("%T: %d getters non-nil, want 1", b, set)
		}
		callAll(t, reflect.ValueOf(f))
	}
	serverBodies := []isServerFrame_Body{
		&ServerFrame_Welcome{Welcome: &Welcome{}}, &ServerFrame_Batch{Batch: &Batch{}}, &ServerFrame_Pong{Pong: &Pong{}},
		&ServerFrame_Error{Error: &Error{}}, &ServerFrame_Convoy{Convoy: &ConvoyState{}}, &ServerFrame_MapEvent{MapEvent: &MapEvent{}},
	}
	for _, b := range serverBodies {
		b.isServerFrame_Body()
		f := &ServerFrame{Body: b}
		set := 0
		for _, got := range []bool{f.GetWelcome() != nil, f.GetBatch() != nil, f.GetPong() != nil,
			f.GetError() != nil, f.GetConvoy() != nil, f.GetMapEvent() != nil} {
			if got {
				set++
			}
		}
		if set != 1 {
			t.Errorf("%T: %d getters non-nil, want 1", b, set)
		}
		callAll(t, reflect.ValueOf(f))
	}
}

// populate sets every non-oneof scalar and message field one level deep.
func populate(m protoreflect.Message) {
	fs := m.Descriptor().Fields()
	for i := 0; i < fs.Len(); i++ {
		f := fs.Get(i)
		if f.ContainingOneof() != nil && !f.HasOptionalKeyword() {
			continue
		}
		switch {
		case f.IsList() && f.Message() != nil:
			m.Mutable(f).List().Append(protoreflect.ValueOfMessage(m.Mutable(f).List().NewElement().Message()))
		case f.IsList():
			m.Mutable(f).List().Append(m.Mutable(f).List().NewElement())
		case f.Message() != nil:
			m.Mutable(f)
		}
	}
}

// callAll calls every exported method that takes no arguments.
func callAll(t *testing.T, v reflect.Value) {
	t.Helper()
	for i := 0; i < v.NumMethod(); i++ {
		name := v.Type().Method(i).Name
		m := v.Method(i)
		if m.Type().NumIn() != 0 {
			continue
		}
		func() {
			defer func() {
				if r := recover(); r != nil && !v.IsZero() {
					t.Errorf("%s.%s panicked: %v", v.Type(), name, r)
				}
			}()
			m.Call(nil)
		}()
	}
}
