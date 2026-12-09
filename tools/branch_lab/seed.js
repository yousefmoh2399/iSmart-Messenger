const path = require('node:path');

async function main() {
  const backend = process.argv[2];
  const load = (name) => require(path.join(backend, name));
  const mongoose = load('node_modules/mongoose');
  const bcrypt = load('node_modules/bcryptjs');
  const User = load('src/models/user.model');
  const Branch = load('src/chat/models/branch.model');
  const Conversation = load('src/chat/models/conversation.model');
  try {
    await mongoose.connect(process.env.MONGODB_URI);
    const username = process.env.ISMART_LAB_USERNAME;
    const passwordHash = await bcrypt.hash(process.env.ISMART_LAB_PASSWORD, 10);
    const owner = await User.create({ username, passwordHash, fullName: 'Branch tester', branchCode: 'LAB' });
    const branch = await Branch.create({ name: 'Branch lab', code: 'LAB', createdBy: owner._id, membersCount: 2 });
    owner.branchId = branch._id;
    await owner.save();
    const peer = await User.create({
      username: 'branch_lab_peer', passwordHash, fullName: 'Branch lab peer', branchId: branch._id, branchCode: 'LAB',
    });
    await Conversation.create({
      type: 'group', name: 'Branch lab', createdBy: owner._id, members: [owner._id, peer._id],
    });
    await Conversation.create({
      type: 'direct',
      directKey: [owner.id, peer.id].sort().join(':'),
      createdBy: owner._id,
      members: [owner._id, peer._id],
    });
  } finally {
    await mongoose.disconnect();
  }
}

main().catch(() => { process.exitCode = 1; });
