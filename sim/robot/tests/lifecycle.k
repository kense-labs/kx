// Verify disposal during mid-episode resets while a temporary joint is live.
import physics;
import engine.domain.machine;
import engine.application.robotics;
import sim.robot.interfaces.model;

fn main() {
    var scene = machine::Scene { .. };
    let err = model::load(scene,embed_file("../scenes/gantry.json"));
    assert(err.len == 0);
    let lift = machine::drive_index(scene,"lift");
    let grip = machine::drive_index(scene,"grip");
    let worlds = physics::world_count();
    var sim = robotics::Simulation { .. };
    defer robotics::close(sim);
    for i in 32 {
        assert(robotics::reset(sim,scene));
        assert(physics::world_count() == worlds + 1 && sim.bodies.len == scene.links.len);
        assert(sim.tick == 0 && sim.completed_at == -1 && sim.joints[grip].id == 0);
        assert(sim.targets[grip] == 0 && sim.targets[lift] == 0);
        sim.targets[lift] = 1.04;
        sim.targets[grip] = 1;
        robotics::advance(sim,scene,200);
        assert(sim.joints[grip].id != 0);
        if i % 2 == 0 {
            sim.targets[grip] = 0;
            robotics::advance(sim,scene,1);
            assert(sim.joints[grip].id == 0);
        }
    }
    robotics::close(sim);
    robotics::close(sim);
    assert(physics::world_count() == worlds && sim.bodies.len == 0 && sim.joints.len == 0);
    var cylinder = machine::Scene { .. };
    assert(model::load(cylinder,embed_file("../scenes/arm.json")).len == 0);
    for i in cylinder.shapes.len { cylinder.shapes[i].kind = machine::CYLINDER; }
    for i in 48 {
        assert(robotics::reset(sim,cylinder));
        robotics::advance(sim,cylinder,12);
        robotics::close(sim);
        assert(physics::world_count() == worlds && physics::misuse_count() == 0);
    }
    print("ok 48 resets with copied cylinder hulls");
    print("ok 32 robot resets during grasp, release and idempotent world disposal");
}
