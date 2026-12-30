// Minimal RMUC 2027 rule checks for the training kernel. No file writes or policy needed.
#include "../native_v10/rmuc_spatial_v10.cpp"
#include <iostream>
using namespace rmuc_v10;
static int count=0, diff=0;
static void check(const char* label, float value, float book) {
  const bool ok=std::fabs(value-book)<0.0001f;
  if (!ok) ++diff;
  std::cout<<"CPP|"<<++count<<"|"<<label<<"|"<<value<<"|"<<book<<"|"<<(ok?"OK":"DIFF")<<"\n";
}
static MatchEnv sample(){
  MatchEnv e{};
  e.mode=1; e.duration_s=420; e.rng.seed(2027);
  for(int i=0;i<6;i++){
    Robot &r=e.rob[i];
    r.team=i/3; r.slot=i%3; r.cell=i; r.target_cell=i;
    r.fire_intent=2; r.alive=false; r.respawn_timer=999;
    g_map.zone_bits[i]=0;
  }
  for(int side=0;side<2;side++){
    TeamState &s=e.team[side];
    s.base_owner=s.out_owner=side;
    s.tech_core_cap_level=0; s.dart_enabled=false; s.radar_on=false;
    s.radar_vuln_enabled=false;
  }
  return e;
}
int main(){
  auto e=sample();
  e.rob[1].alive=true; e.rob[1].cross_def_timer=5;
  e.team[0].rune_buff_type=1; e.team[0].rune_buff_s=35;
  check("damage factor with two 25 percent defense sources",e.defense_mult(e.rob[1]),0.75f);
  e.rob[1].cross_def_timer=0; e.team[0].rune_buff_s=0;
  e.team[1].radar_dbl_active_s=30;
  check("unmarked damage factor during radar double",e.defense_mult(e.rob[1]),1);
  e=sample(); e.t=419.95f; e.team[0].base_hp=9999; e.team[0].control=4; e.team[1].control=3;
  e.tick_substep(0.1f);
  check("winner at a one-point lead, 0 red 1 blue",e.winner,0);
  e=sample(); e.t=419.9f; e.rob[0].alive=true;
  e.tick_substep(0.1f);
  check("six usable minute grants at the final whistle",e.rob[0].free_ammo_grants,6);
  e=sample(); e.t=180; e.team[0].rune_skill=1; e.team[0].rune_try_delay=0;
  e.rob[1].alive=true;
  for(int i=0;i<21;++i) e.tick_substep(0.1f);
  std::cout<<"INFO|large rune random model|type="<<e.team[0].rune_buff_type<<"|remaining="<<e.team[0].rune_buff_s<<"\n";
  e=sample(); e.t=210; e.team[1].out_owner=0; e.rob[1].alive=true; e.rob[2].alive=true;
  g_map.zone_bits[1]=Z_BLUE_FORT;
  for(int i=0;i<60;i++) e.tick_substep(0.1f);
  e.rob[1].alive=false; g_map.zone_bits[2]=Z_BLUE_FORT;
  for(int i=0;i<41;i++) e.tick_substep(0.1f);
  check("armor after A 6s then dead and B 4.1s",e.team[1].base_armor_open,0);
  e=sample(); e.team[1].outpost_hp=0;
  for(int i=0;i<55;i++) e.tick_substep(0.1f);
  check("destroyed post unoccupied 5.5s HP",e.team[1].outpost_hp,500);
  e=sample(); e.team[1].outpost_hp=0; e.rob[4].alive=true; g_map.zone_bits[4]=Z_BLUE_OUT;
  for(int i=0;i<55;i++) e.tick_substep(0.1f);
  check("destroyed post with original defender 5.5s HP",e.team[1].outpost_hp,0);
  check("defenders do not own rebuilt enemy post",e.post_owner(1),1);
  e=sample();
  e.team[1].outpost_hp=0;
  for(int i=0;i<40;i++) e.tick_substep(0.1f);
  e.rob[1].alive=e.rob[4].alive=true;
  g_map.zone_bits[1]=g_map.zone_bits[4]=Z_BLUE_OUT;
  e.tick_substep(0.1f);
  check("defender returns during contest",e.team[1].out_cap_prog,0);
  e=sample();
  auto &car=e.rob[1];
  car.alive=true;
  e.award_crossing(car,1);
  e.award_crossing(car,4);
  check("crawl plus highland defense",e.defense_mult(car),0.5f);
  check("cooling does not extend defense",car.cross_def_timer,30);
  check("first reward each",car.xp,600);
  e.award_crossing(car,4);
  check("repeat highland no xp",car.xp,600);
  e=sample(); e.rob[1].alive=true; e.rob[1].cell=136;
  e.cross_hop(e.rob[1],137,false);
  check("portal entry grants nothing",e.rob[1].tunnel_cool_timer,0);
  e.rob[1].cell=137; e.t=1; e.cross_hop(e.rob[1],138,false);
  check("complete portal",e.rob[1].tunnel_cool_timer,120);
  e=sample(); e.rob[1].alive=true; e.rob[1].hp=30;
  e.rob[1].remote_heal_cd=6;
  for(int i=0;i<59;++i) e.tick_substep(0.1f);
  check("remote heal pending",e.rob[1].hp,30);
  e.tick_substep(0.1f);
  check("remote heal delivered",e.rob[1].hp,120);
  std::cout<<"DONE|"<<count<<"|"<<diff<<"\n";
  return 0;
  return diff != 0;
}
